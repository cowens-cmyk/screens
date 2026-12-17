import Foundation
import Testing
@testable import PresenterCore

@Suite struct ShepherdChordMatchTests {

    private static let chart = """
    Verse 1
    [1]I'll praise when I'm [5]sure
    [4]Praise when I'm [1]doubting

    Chorus
    [1]Holy for[1sus]ever [1]
    """

    private func song(_ chart: String = Self.chart) throws -> Presentation {
        let detail = ShepherdClient.SongDetail(
            id: "s1", title: "Praise", defaultKey: "A",
            arrangements: [ShepherdClient.SongArrangement(id: "a1", name: "Default", sequence: [])],
            chordChart: chart, originalKey: "A", defaultArrangementId: "a1",
            chart: ShepherdClient.ChartInfo(format: "ChordPro", hasChart: true, writtenKey: "A"))
        return try #require(ShepherdSongImport.presentation(song: detail, arrangement: detail.arrangements.first))
    }

    private func line(_ presentation: Presentation, _ words: String) throws -> ChordEdits.LineRef {
        try #require(ChordEdits.lines(of: presentation).first {
            ShepherdChordMatch.normalized($0.text) == ShepherdChordMatch.normalized(words)
        })
    }

    @Test func aWordSpelledOtherwiseKeepsItsChord() throws {
        // The chart's "heav'nly" is the song's "heavenly": its chord stays
        // on it, not on "song" after it.
        let chart = try song("Verse 2\n[6m7]Which inspire your [5]heav'nly [4(2)]song")
        let mine = try song("Verse 2\nWhich inspire your heavenly song")
        let result = ShepherdChordMatch.matching(mine, to: chart)
        let ref = try line(result.presentation, "Which inspire your heavenly song")
        let chords = ChordEdits.chords(at: ref, in: result.presentation)
        #expect(chords.map(\.symbol) == ["6m7", "5", "4(2)"])
        #expect(chords.map(\.column) == [0, 19, 28])
    }

    @Test func aChordRowEndingAPartGoesAfterItsLastLine() throws {
        // "[4m]  [5m]" after the chorus's last line: played at its end.
        let chart = try song("Chorus\nShall [3]come to thee O [4m]I[7]sra[1m]el\n[4m]  [5m]")
        let mine = try song("Chorus\nShall come to thee O Israel")
        let result = ShepherdChordMatch.matching(mine, to: chart)
        let ref = try line(result.presentation, "Shall come to thee O Israel")
        let chords = ChordEdits.chords(at: ref, in: result.presentation)
        #expect(chords.map(\.symbol) == ["3", "4m", "7", "1m", "4m", "5m"])
        #expect(chords.suffix(2).allSatisfy { $0.column == ref.text.count })
    }

    @Test func aBarCountPartIsAChordPart() throws {
        // "[4]  (1 bar)": the chord shows; "1 bar" doesn't.
        let text = "Verse 1\n[1]Hello there\n\nBreakdown\n[4]  (1 bar)\n\nChorus\n[1]Holy forever"
        let chart = try song(text)
        var mine = chart
        let names = Dictionary((mine.sections ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let index = try #require(mine.slides.firstIndex { $0.sectionId.flatMap { names[$0] } == "Breakdown" })
        mine.slides[index].objects = []
        let result = ShepherdChordMatch.matching(mine, to: chart)
        let object = try #require(ChordEdits.lyricObject(of: result.presentation.slides[index]))
        #expect((object.chords ?? []).map(\.symbol) == ["4"])
        #expect(object.text == "")
        #expect(result.chordOnlySlides == 1)
    }

    @Test func aSongAsTheChartBuildsItIsLeftAlone() throws {
        let chart = try song()
        let result = ShepherdChordMatch.matching(chart, to: chart)
        #expect(!result.changed)
        #expect(result.unmatchedLines == 0)
        #expect(result.matchedLines > 0)
    }

    @Test func changedChordsGoBackToTheCharts() throws {
        let chart = try song()
        var mine = chart
        let ref = try line(mine, "Holy forever")
        mine = ChordEdits.settingChords([ChordPlacement(line: ref.line, column: 0, symbol: "1")], at: ref, in: mine)
        let result = ShepherdChordMatch.matching(mine, to: chart)
        #expect(result.changedLines == 1)
        #expect(ChordEdits.chords(at: ref, in: result.presentation).map(\.symbol) == ["1", "1sus", "1"])
    }

    @Test func handEditsOnMatchedLinesAreDropped() throws {
        let chart = try song()
        var mine = chart
        let ref = try line(mine, "Holy forever")
        mine = ChordEdits.settingChords([ChordPlacement(line: ref.line, column: 0, symbol: "4")], at: ref, in: mine)
        mine.chordEdits = ChordEdits.recordingAll(in: mine) { $0.text == ref.text }
        #expect(mine.chordEdits?.count == 1)
        let result = ShepherdChordMatch.matching(mine, to: chart)
        #expect(result.droppedHandEdits == 1)
        #expect(result.presentation.chordEdits == nil)
        #expect(ChordEdits.chords(at: ref, in: result.presentation).map(\.symbol) == ["1", "1sus", "1"])
    }

    @Test func wordsTheChartLacksKeepTheirChords() throws {
        let chart = try song()
        var mine = chart
        // The words on one line changed in Screens.
        let ref = try line(mine, "Holy forever")
        let slide = try #require(mine.slides.firstIndex { $0.id == ref.slideID })
        let object = try #require(mine.slides[slide].objects.firstIndex { $0.id == ref.objectID })
        var lines = mine.slides[slide].objects[object].text.components(separatedBy: "\n")
        lines[ref.line] = "Glory to the Lamb"
        mine.slides[slide].objects[object].text = lines.joined(separator: "\n")
        let result = ShepherdChordMatch.matching(mine, to: chart)
        #expect(result.unmatchedLines == 1)
        let kept = try line(result.presentation, "Glory to the Lamb")
        #expect(ChordEdits.chords(at: kept, in: result.presentation) == ChordEdits.chords(at: kept, in: mine))
    }

    @Test func apostrophesDontSplitWords() {
        #expect(ShepherdChordMatch.normalized("I’ll praise when I’m sure") == ShepherdChordMatch.normalized("Ill praise when Im sure"))
    }

    @Test func chordsStayOverTheirWordsWhenPunctuationDiffers() {
        let moved = ShepherdChordMatch.moving(
            [ChordPlacement(line: 0, column: 0, symbol: "1"), ChordPlacement(line: 0, column: 19, symbol: "5")],
            from: "Ill praise when Im sure", to: "I’ll praise, when I’m sure")
        #expect(moved.map(\.column) == [0, 22])
    }

    @Test func chordsFollowTheirWordsAcrossOtherLineBreaks() throws {
        let chart = try song()
        // The verse's two lines as one in Screens, with no chords.
        var mine = chart
        let first = try line(mine, "I'll praise when I'm sure")
        let second = try line(mine, "Praise when I'm doubting")
        #expect(first.slideID == second.slideID)
        let slide = try #require(mine.slides.firstIndex { $0.id == first.slideID })
        let object = try #require(mine.slides[slide].objects.firstIndex { $0.id == first.objectID })
        mine.slides[slide].objects[object].text = "\(first.text) \(second.text)"
        mine.slides[slide].objects[object].chords = nil
        let result = ShepherdChordMatch.matching(mine, to: chart)
        let joined = try line(result.presentation, "\(first.text) \(second.text)")
        #expect(ChordEdits.chords(at: joined, in: result.presentation).map(\.symbol) == ["1", "5", "4", "1"])
        #expect(result.unmatchedLines == 0)
    }

    @Test func syllableChordsStayOnTheirLine() throws {
        // Chart and song with words that don't line up at the line's end.
        let chart = try song("""
        Chorus
        And the angels [42]cry Ho [6m7]ly [5]
        All creation [1/3]cries
        """)
        var mine = chart
        let ref = try line(mine, "And the angels cry Ho ly")
        let slide = try #require(mine.slides.firstIndex { $0.id == ref.slideID })
        let object = try #require(mine.slides[slide].objects.firstIndex { $0.id == ref.objectID })
        var lines = mine.slides[slide].objects[object].text.components(separatedBy: "\n")
        lines[ref.line] = "And the angels cry Holy"
        mine.slides[slide].objects[object].text = lines.joined(separator: "\n")
        let result = ShepherdChordMatch.matching(mine, to: chart)
        let holy = try line(result.presentation, "And the angels cry Holy")
        #expect(ChordEdits.chords(at: holy, in: result.presentation).map(\.symbol).contains("6m7"))
        let next = try line(result.presentation, "All creation cries")
        #expect(ChordEdits.chords(at: next, in: result.presentation).map(\.symbol) == ["1/3"])
    }

    /// "freedom [4/6] Your stripes": the song breaks the line before "Your",
    /// and the chord starts the second line, as in the chart.
    @Test func aChordInTheGapGoesWithTheWordAfterIt() throws {
        let chart = try song("""
        Bridge 1
        [1] Your cross my freedom [4/6] Your stripes my healing
        """)
        var mine = chart
        // The import may already show the line in its two halves; the
        // operator's copy is split there either way, without chords.
        let whole = ShepherdChordMatch.normalized("Your cross my freedom Your stripes my healing")
        if let ref = ChordEdits.lines(of: mine).first(where: { ShepherdChordMatch.normalized($0.text) == whole }) {
            let slide = try #require(mine.slides.firstIndex { $0.id == ref.slideID })
            let object = try #require(mine.slides[slide].objects.firstIndex { $0.id == ref.objectID })
            mine.slides[slide].objects[object].text = "Your cross my freedom \nYour stripes my healing"
        }
        for slide in mine.slides.indices {
            for object in mine.slides[slide].objects.indices { mine.slides[slide].objects[object].chords = nil }
        }
        let result = ShepherdChordMatch.matching(mine, to: chart)
        let first = try line(result.presentation, "Your cross my freedom")
        let second = try line(result.presentation, "Your stripes my healing")
        #expect(ChordEdits.chords(at: first, in: result.presentation).map(\.symbol) == ["1"])
        #expect(ChordEdits.chords(at: second, in: result.presentation).map { "\($0.column):\($0.symbol)" } == ["0:4/6"])
    }

    /// The chart sings a line three times, the song shows it once: the
    /// line gets its chords once, not the other repeats' piled on it.
    @Test func repeatsTheSongLacksDontPileUp() throws {
        let chart = try song("""
        Chorus
        [6m7]Great is Your [1/3]faithfulness to [1]me
        [6m7]Great is Your [1/3]faithfulness to [1]me
        [6m7]Great is Your [1/3]faithfulness to [1]me
        """)
        var mine = chart
        // Only the first line kept.
        for index in mine.slides.indices {
            for object in mine.slides[index].objects.indices where mine.slides[index].objects[object].objectKind == .text {
                let first = mine.slides[index].objects[object].text.components(separatedBy: "\n").first ?? ""
                mine.slides[index].objects[object].text = first
                mine.slides[index].objects[object].chords = nil
            }
        }
        mine.slides = Array(mine.slides.filter { $0.objects.contains { !$0.text.isEmpty } }.prefix(1))
        let result = ShepherdChordMatch.matching(mine, to: chart)
        let ref = try line(result.presentation, "Great is Your faithfulness to me")
        #expect(ChordEdits.chords(at: ref, in: result.presentation).map(\.symbol) == ["6m7", "1/3", "1"])
    }

    /// A song imported before Screens joined a word split around a chord
    /// ("faithful [Gb]- ness") shows it split; matching joins it and puts
    /// the chord inside it, as the chart has it.
    @Test func aWordShownSplitIsJoined() throws {
        let chart = try song("""
        Chorus
        I’m standing on Your [5]faithful [4]- ness
        """)
        var mine = chart
        let ref = try line(mine, "I’m standing on Your faithfulness")
        let slide = try #require(mine.slides.firstIndex { $0.id == ref.slideID })
        let object = try #require(mine.slides[slide].objects.firstIndex { $0.id == ref.objectID })
        mine.slides[slide].objects[object].text = "I’m standing on Your faithful ness"
        mine.slides[slide].objects[object].chords = [ChordPlacement(line: 0, column: 20, symbol: "5"),
                                                     ChordPlacement(line: 0, column: 20, symbol: "4")]
        let result = ShepherdChordMatch.matching(mine, to: chart)
        #expect(result.joinedWords == ["faithful ness"])
        let joined = try line(result.presentation, "I’m standing on Your faithfulness")
        #expect(joined.text == "I’m standing on Your faithfulness")
        let theirs = try line(chart, "I’m standing on Your faithfulness")
        #expect(ChordEdits.chords(at: joined, in: result.presentation).map { "\($0.column):\($0.symbol)" }
            == ChordEdits.chords(at: theirs, in: chart).map { "\($0.column):\($0.symbol)" })
        #expect(ChordEdits.chords(at: joined, in: result.presentation).map(\.symbol) == ["5", "4"])
        #expect(result.changed)
    }

    @Test func twoRealWordsAreNotJoined() throws {
        let chart = try song("""
        Verse 1
        [1]Every one of us, every[4]one
        """)
        let result = ShepherdChordMatch.matching(chart, to: chart)
        #expect(result.joinedWords.isEmpty)
    }

    /// An Intro left blank by an older import shows the chart's chord row.
    @Test func aWordlessPartGetsTheChartsChordRows() throws {
        let chart = try song("""
        Intro
        [1] [4] [6m7] [5]

        Verse 1
        [1]I'll praise when I'm [5]sure
        """)
        var mine = chart
        let intro = try #require(mine.slides.firstIndex { slide in
            slide.objects.allSatisfy { ShepherdChordMatch.normalized($0.text).isEmpty } && slide.objects.contains { !($0.chords ?? []).isEmpty }
        })
        mine.slides[intro].objects = []
        let result = ShepherdChordMatch.matching(mine, to: chart)
        #expect(result.chordOnlySlides == 1)
        #expect(result.changed)
        let object = try #require(ChordEdits.lyricObject(of: result.presentation.slides[intro]))
        #expect(object.chords?.map(\.symbol) == ["1", "4", "6m7", "5"])
        #expect(ShepherdChordMatch.normalized(object.text).isEmpty)
        // Matching again changes nothing.
        #expect(!ShepherdChordMatch.matching(result.presentation, to: chart).changed)
    }

    /// The chart writes a bridge three times with other chords each time;
    /// the song has it as three parts. Each gets its own pass's chords.
    @Test func eachPassOfARepeatedPartGetsItsOwnChords() throws {
        let chart = try song("""
        Bridge
        I have [1]decided to follow [4]Jesus

        Bridge
        The cross be[6m]fore me the world be[5]hind me

        Bridge
        I have [6m]decided to follow [5]Jesus
        """)
        // The song: Bridge 1a, Bridge 2, Bridge 1b, from the chart's slides.
        var mine = chart
        let names = ["Bridge 1a", "Bridge 2", "Bridge 1b"]
        mine.sections = names.map { PresentationSection(id: $0, name: $0) }
        var index = 0
        for s in mine.slides.indices where mine.slides[s].objects.contains(where: { !ShepherdChordMatch.normalized($0.text).isEmpty }) {
            mine.slides[s].sectionId = names[min(index, 2)]
            index += 1
            for o in mine.slides[s].objects.indices { mine.slides[s].objects[o].chords = nil }
        }
        let result = ShepherdChordMatch.matching(mine, to: chart)
        let decided = ChordEdits.lines(of: result.presentation).filter { $0.text.contains("decided") }
        #expect(decided.count == 2)
        #expect(decided.map { ChordEdits.chords(at: $0, in: result.presentation).map(\.symbol) } == [["1", "4"], ["6m", "5"]])
    }

    /// "of [1sus]Jesus [1]" ends a chart line; the song runs it on into
    /// "Over every heart". The 1 stays after "Jesus", not over "Over".
    @Test func aChordEndingAChartLineStaysBeforeTheNextWords() throws {
        let chart = try song("""
        Verse 1
        Speak the name of [1sus]Jesus [1]
        [6m7]Over every heart
        """)
        var mine = chart
        let first = try line(mine, "Speak the name of Jesus")
        let slide = try #require(mine.slides.firstIndex { $0.id == first.slideID })
        let object = try #require(mine.slides[slide].objects.firstIndex { $0.id == first.objectID })
        mine.slides[slide].objects[object].text = "Speak the name of Jesus Over every heart"
        mine.slides[slide].objects[object].chords = nil
        let result = ShepherdChordMatch.matching(mine, to: chart)
        let joined = try line(result.presentation, "Speak the name of Jesus Over every heart")
        let placed = ChordEdits.chords(at: joined, in: result.presentation)
        #expect(placed.map(\.symbol) == ["1sus", "1", "6m7"])
        let over = "Speak the name of Jesus ".count
        #expect(placed[1].column < over)
        #expect(placed[2].column == over)
    }

    /// Chords as charts write them: in parentheses ("(4)", "(1sus … 1)"),
    /// with their own parentheses ("2m7(4)"), and after a bracket left open.
    @Test func chartChordsInParenthesesAndOpenBracketsAreKept() throws {
        let chart = try song("""
        Chorus
        You [6m]turned me [2m7(4)]around
        Halle[1]lu [5(4)]- jah[(4)]
        Your name is [1]life [(1sus] [1)]

        Outro
        [1] [1/3 [4] [5/7] [1]
        """)
        let lines = ChordEdits.lines(of: chart)
        func symbols(_ words: String) -> [String] {
            lines.first { ShepherdChordMatch.normalized($0.text) == ShepherdChordMatch.normalized(words) }
                .map { ChordEdits.chords(at: $0, in: chart).map(\.symbol) } ?? []
        }
        #expect(symbols("You turned me around") == ["6m", "2m7(4)"])
        #expect(symbols("Hallelujah") == ["1", "5(4)", "(4)"])
        #expect(symbols("Your name is life") == ["1", "(1sus", "1)"])
        let outro = chart.slides.compactMap { ChordEdits.lyricObject(of: $0) }
            .first { ShepherdChordMatch.normalized($0.text).isEmpty && ($0.chords?.count ?? 0) == 5 }
        #expect(outro?.chords?.map(\.symbol) == ["1", "1/3", "4", "5/7", "1"])
        #expect(ChordMath.display("(Gb)", musicKey: "Db", displayKey: nil, notation: .numbers) == "(4)")
        #expect(ChordMath.display("Ebm7(4)", musicKey: "Db", displayKey: nil, notation: .numbers) == "2m7(4)")
        #expect(ChordMath.display("Gbma9", musicKey: "Db", displayKey: nil, notation: .numbers) == "4ma9")
    }

    /// Screens' "Chorus 1" is the chart's Chorus and Post-Chorus: a chorus
    /// line sharing only "You" and "me" with the post-chorus still gets the
    /// chorus's chords.
    @Test func aLineSharingAFewWordsWithAnotherPartIsntItsLine() throws {
        let chart = try song("""
        Chorus
        [4]Thank You [1]Jesus [6m]You have [5sus]set me free

        Post-Chorus
        [4]Hallelujah it [5]really is
        You [1]welcomed me in and You [5]gave me peace
        """)
        var mine = chart
        // One section holding both parts' words.
        mine.sections = [PresentationSection(id: "c1", name: "Chorus 1")]
        for s in mine.slides.indices { mine.slides[s].sectionId = "c1" }
        for s in mine.slides.indices { for o in mine.slides[s].objects.indices { mine.slides[s].objects[o].chords = nil } }
        let result = ShepherdChordMatch.matching(mine, to: chart)
        let thank = try line(result.presentation, "Thank You Jesus You have set me free")
        #expect(ChordEdits.chords(at: thank, in: result.presentation).map(\.symbol) == ["4", "1", "6m", "5sus"])
    }

    /// A chord between spaces leaves no extra space once it comes out: not
    /// before the first word, not two between words, not after the last.
    @Test func importedLinesHaveOneSpaceBetweenWords() throws {
        let chart = try song("""
        Chorus
        [1] Oh God, my God I [5/7]need You,[6m7] oh God
        Thank You [1] Jesus    [6m] You have [5sus]set me free [1]
        """)
        let lines = ChordEdits.lines(of: chart).filter { !$0.text.isEmpty }
        for ref in lines {
            #expect(!ref.text.hasPrefix(" "))
            #expect(!ref.text.hasSuffix(" "))
            #expect(!ref.text.contains("  "))
        }
        let thank = try line(chart, "Thank You Jesus You have set me free")
        let placed = ChordEdits.chords(at: thank, in: chart)
        let text = Array(thank.text)
        // 1 on "Jesus", 6m on "You", 1 after "free".
        #expect(String(text[placed[0].column...]).hasPrefix("Jesus"))
        #expect(String(text[placed[1].column...]).hasPrefix("You have"))
        #expect(placed.last?.column == text.count)
    }

    /// An older import's spacing is tidied, chords kept on their words.
    @Test func matchingTidiesExtraSpaces() throws {
        let chart = try song("""
        Verse 1
        [1]I'll praise when I'm [5]sure
        """)
        var mine = chart
        let ref = try line(mine, "I'll praise when I'm sure")
        let slide = try #require(mine.slides.firstIndex { $0.id == ref.slideID })
        let object = try #require(mine.slides[slide].objects.firstIndex { $0.id == ref.objectID })
        mine.slides[slide].objects[object].text = " I'll praise  when I'm sure "
        mine.slides[slide].objects[object].chords = [ChordPlacement(line: 0, column: 1, symbol: "1"),
                                                     ChordPlacement(line: 0, column: 22, symbol: "5")]
        let result = ShepherdChordMatch.matching(mine, to: chart)
        #expect(result.spacedLines == 1)
        #expect(result.changed)
        let tidied = result.presentation.slides[slide].objects[object]
        #expect(tidied.text == "I'll praise when I'm sure")
        #expect(tidied.chords?.map { "\($0.column):\($0.symbol)" } == ["0:1", "21:5"])
    }

    /// The song calls a wordless part "Turnaround" where the chart says
    /// "Refrain": it takes the chart's chords for the part in that place.
    @Test func aWordlessPartNamedOtherwiseTakesTheChartsPartInItsPlace() throws {
        let chart = try song("""
        Chorus
        [4]Thank You [1]Jesus

        Refrain
        [1] [1] [4] [4]

        Verse 2
        [1]Amazing grace how [4]sweet the sound
        """)
        var mine = chart
        // Rename the chart's Refrain to Turnaround and blank its chords.
        guard let refrain = mine.sections?.firstIndex(where: { $0.name == "Refrain" }) else { Issue.record("no refrain"); return }
        mine.sections?[refrain].name = "Turnaround"
        let id = mine.sections![refrain].id
        for s in mine.slides.indices where mine.slides[s].sectionId == id {
            for o in mine.slides[s].objects.indices { mine.slides[s].objects[o].chords = nil }
        }
        let result = ShepherdChordMatch.matching(mine, to: chart)
        #expect(result.chordOnlySlides == 1)
        let slide = try #require(result.presentation.slides.first { $0.sectionId == id })
        #expect(ChordEdits.lyricObject(of: slide)?.chords?.map(\.symbol) == ["1", "1", "4", "4"])
    }
}

/// Chords brought back on their own after a song's words were edited.
@Suite struct ShepherdChordFollowTests {

    private static let chart = """
    Verse 1
    [1]Long ago a [5]promise was made
    [4]Hope would come and [1]set us free

    Bridge
    [6m]Oh what a [4]gift to us
    [1]Name above [5]every name

    Vamp
    [4sus2]   [5sus4]
    """

    private func song() throws -> Presentation {
        let detail = ShepherdClient.SongDetail(
            id: "s1", title: "Hope", defaultKey: "G",
            arrangements: [ShepherdClient.SongArrangement(id: "a1", name: "Default", sequence: [])],
            chordChart: Self.chart, originalKey: "G", defaultArrangementId: "a1",
            chart: ShepherdClient.ChartInfo(format: "ChordPro", hasChart: true, writtenKey: "G"))
        return try #require(ShepherdSongImport.presentation(song: detail, arrangement: detail.arrangements.first))
    }

    private func bracketed(_ p: Presentation) -> String {
        ChordEdits.lines(of: p).map { ref in
            ChordMath.bracketed(ref.text, chords: ChordEdits.chords(at: ref, in: p).map {
                ChordPlacement(line: 0, column: $0.column, symbol: $0.symbol)
            })
        }.joined(separator: "\n")
    }

    /// The words cut from `from` and pasted at the end of the line `onto`,
    /// as the canvas edits them.
    private func cutAndPaste(_ words: String, after onto: String, in song: Presentation) throws -> Presentation {
        var result = song
        func edit(_ change: (String) -> String?) throws {
            for s in result.slides.indices {
                for o in result.slides[s].objects.indices {
                    if let text = change(result.slides[s].objects[o].text) {
                        result.slides[s].objects[o].replaceText(with: text)
                        return
                    }
                }
            }
            Issue.record("words not found")
        }
        try edit { $0.contains(words) ? $0.replacingOccurrences(of: words, with: "") : nil }
        try edit { $0.contains(onto) ? $0.replacingOccurrences(of: onto, with: onto + "\n" + words) : nil }
        return result
    }

    @Test func aSongAlreadyRightIsLeftAlone() throws {
        let chart = try song()
        #expect(ShepherdChordMatch.following(chart, chart: chart) == nil)
    }

    @Test func wordsCutAndPastedGetTheirChordsBack() throws {
        let chart = try song()
        let edited = try cutAndPaste("Hope would come and set us free", after: "Oh what a gift to us", in: chart)
        #expect(!bracketed(edited).contains("[4]Hope"))
        let fixed = try #require(ShepherdChordMatch.following(edited, chart: chart))
        #expect(bracketed(fixed).contains("[4]Hope would come and [1]set us free"))
        #expect(bracketed(fixed).contains("[6m]Oh what a [4]gift to us"))
        #expect(fixed.slides.map { $0.objects.map(\.text) }.count == edited.slides.count)
        // The second look changes nothing, so nothing is written again.
        #expect(ShepherdChordMatch.following(fixed, chart: chart) == nil)
    }

    @Test func aWordTypedOverGetsItsChordBack() throws {
        let chart = try song()
        var edited = chart
        for s in edited.slides.indices {
            for o in edited.slides[s].objects.indices where edited.slides[s].objects[o].text.contains("promise") {
                let text = edited.slides[s].objects[o].text
                edited.slides[s].objects[o].replaceText(with: text.replacingOccurrences(of: "promise", with: ""))
                edited.slides[s].objects[o].replaceText(with: text)
            }
        }
        #expect(!bracketed(edited).contains("[5]promise"))
        let fixed = try #require(ShepherdChordMatch.following(edited, chart: chart))
        #expect(bracketed(fixed) == bracketed(chart))
    }

    @Test func chordsSetByHandStay() throws {
        let chart = try song()
        var edited = chart
        let ref = try #require(ChordEdits.lines(of: edited).first { $0.text.hasPrefix("Name above") })
        edited = ChordEdits.settingChords([ChordPlacement(line: ref.line, column: 0, symbol: "2m")], at: ref, in: edited)
        edited.chordEdits = ChordEdits.recordingAll(in: edited) { $0 == ref }
        #expect(ShepherdChordMatch.following(edited, chart: chart) == nil)
        // And they stay when another line needs its chords back.
        let moved = try cutAndPaste("Hope would come and set us free", after: "Oh what a gift to us", in: edited)
        let fixed = try #require(ShepherdChordMatch.following(moved, chart: chart))
        #expect(bracketed(fixed).contains("[2m]Name above every name"))
        #expect(bracketed(fixed).contains("[4]Hope would come"))
        #expect(fixed.chordEdits == moved.chordEdits)
    }

    @Test func splitWordsAndOwnWordsStay() throws {
        let chart = try song()
        var edited = chart
        let ref = try #require(ChordEdits.lines(of: edited).first { $0.text.hasPrefix("Name above") })
        let s = try #require(edited.slides.firstIndex { $0.id == ref.slideID })
        let o = try #require(edited.slides[s].objects.firstIndex { $0.id == ref.objectID })
        edited.slides[s].objects[o].replaceText(
            with: edited.slides[s].objects[o].text.replacingOccurrences(of: "Name above every name", with: "Name a bove every name\nOur own words here"))
        let fixed = ShepherdChordMatch.following(edited, chart: chart) ?? edited
        #expect(bracketed(fixed).contains("Our own words here"))
        #expect(ChordEdits.lines(of: fixed).contains { $0.text == "Name a bove every name" })
    }

    /// A song nobody edited, imported by a Screens that left chords out.
    @Test func aSongStillAsImportedGetsChordsItsImportLeftOut() throws {
        let chart = try song()
        #expect(ShepherdChordMatch.following(chart, chart: chart) == nil)
        var older = chart
        let ref = try #require(ChordEdits.lines(of: older).first { $0.text.hasPrefix("Name above") })
        older = ChordEdits.settingChords([], at: ref, in: older)
        older.shepherdImportHash = ShepherdSongImport.fingerprint(older)
        #expect(ShepherdChordMatch.following(older, chart: chart)?.slides == chart.slides)
    }

    /// An instrumental of several rows is put right like one of a single row.
    @Test func everyRowOfAWordlessPartComesBack() throws {
        let detail = ShepherdClient.SongDetail(
            id: "s1", title: "Rows", defaultKey: "D", chordChart: """
            Instrumental
            [5m]  [5madd9]  [b3]
            [b7maj7]  [4]

            Verse
            [1]Filled with wonder
            """, originalKey: "D")
        let chart = try #require(ShepherdSongImport.presentation(song: detail, arrangement: nil))
        var older = chart
        let s = try #require(older.slides.firstIndex { $0.objects.contains { ($0.chords ?? []).count == 5 } })
        let o = try #require(older.slides[s].objects.firstIndex { ($0.chords ?? []).count == 5 })
        older.slides[s].objects[o].chords?.removeAll { $0.symbol == "5madd9" }
        #expect(ShepherdChordMatch.following(older, chart: chart)?.slides == chart.slides)
    }

    @Test func aFlatBeforeANumberIsNoLetter() {
        for symbol in ["b3", "b7maj7", "(b7)", "#4", "6m7", "4/6"] { #expect(ShepherdChordMatch.isNumbered(symbol)) }
        for symbol in ["Bb", "B", "F#m", "(G/B)"] { #expect(!ShepherdChordMatch.isNumbered(symbol)) }
    }

    /// Chords after the last word share its spot: all of them come back,
    /// a repeated one too, in the order they are played.
    @Test func chordsAfterTheLastWordKeepTheirOrder() throws {
        let placed = ["4", "1/3", "1", "4"].map { ChordPlacement(line: 0, column: 5, symbol: $0) }
        #expect(ChordMath.bracketed("again", chords: placed) == "again[4][1/3][1][4]")
        var chart = try song()
        let ref = try #require(ChordEdits.lines(of: chart).first { $0.text.hasPrefix("Name above") })
        chart = ChordEdits.settingChords(
            placed.map { ChordPlacement(line: ref.line, column: ref.text.count, symbol: $0.symbol) }, at: ref, in: chart)
        let bare = ChordEdits.settingChords([], at: ref, in: chart)
        let fixed = try #require(ShepherdChordMatch.following(bare, chart: chart))
        #expect(bracketed(fixed).contains("Name above every name[4][1/3][1][4]"))
    }

    /// Lines the chart breaks elsewhere, hyphens and a band note: right as
    /// they read, so only the line that lost its chord changes.
    @Test func linesThatReadAsTheChartAreNotTouched() throws {
        func built(_ text: String) throws -> Presentation {
            let detail = ShepherdClient.SongDetail(
                id: "s1", title: "Ring", defaultKey: "G",
                arrangements: [ShepherdClient.SongArrangement(id: "a1", name: "Default", sequence: [])],
                chordChart: text, originalKey: "G", defaultArrangementId: "a1",
                chart: ShepherdClient.ChartInfo(format: "ChordPro", hasChart: true, writtenKey: "G"))
            return try #require(ShepherdSongImport.presentation(song: detail, arrangement: detail.arrangements.first))
        }
        let chart = try built("""
        Chorus
        [4]leaves the ninety-[1]nine
        [6m]I could not [5]earn it
        There is One [1]worthy [1sus4]
        Of all glory and [4]praise

        Ending
        [6m]  (let ring)
        """)
        var song = chart
        song.shepherdImportHash = nil
        // The lines as the song has them.
        let wanted = [
            ("leaves the ninetynine\nI could not earn it", [(0, 0, "4"), (0, 17, "1"), (1, 12, "5")]),
            ("There is One worthy\nOf all glory and praise", [(0, 13, "1"), (0, 19, "1sus4"), (1, 17, "4")]),
            ("let ring", [(0, 0, "6m")]),
        ]
        let slide = try #require(song.slides.first { $0.objects.contains { $0.objectKind == .text } })
        let last = try #require(song.slides.last { $0.objects.contains { $0.objectKind == .text } })
        song.slides = wanted.enumerated().map { index, want in
            var made = index == 2 ? last : slide
            made.id = "s\(index)"
            let o = made.objects.firstIndex { $0.objectKind == .text }!
            made.objects[o].id = "o\(index)"
            made.objects[o].text = want.0
            made.objects[o].chords = want.1.map { ChordPlacement(line: $0.0, column: $0.1, symbol: $0.2) }
            return made
        }
        let fixed = try #require(ShepherdChordMatch.following(song, chart: chart))
        #expect(bracketed(fixed) == """
        [4]leaves the ninety[1]nine
        [6m]I could not [5]earn it
        There is One [1]worthy[1sus4]
        Of all glory and [4]praise
        [6m]let ring
        """)
        #expect(ShepherdChordMatch.following(fixed, chart: chart) == nil)
    }

    @Test func chordsTypedInTheSongEditorAreKeptAsTheOperators() throws {
        let chart = try song()
        var cards = SongSlides.cards(from: chart)
        let c = try #require(cards.firstIndex { $0.lines.contains { $0.words.hasPrefix("Name above") } })
        let l = try #require(cards[c].lines.firstIndex { $0.words.hasPrefix("Name above") })
        cards[c].lines[l].chords = "2m"
        var edited = chart
        SongSlides.applyRecording(cards, to: &edited)
        #expect(edited.chordEdits?.map(\.text) == ["Name above every name"])
        #expect(ShepherdChordMatch.following(edited, chart: chart) == nil)
        // Saving with no chord typed records nothing.
        var same = chart
        SongSlides.applyRecording(SongSlides.cards(from: chart), to: &same)
        #expect(same.chordEdits == nil)
    }
}
