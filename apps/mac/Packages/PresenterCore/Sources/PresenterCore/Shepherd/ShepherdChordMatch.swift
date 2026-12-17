import Foundation

/// A song's chords made to match its Shepherd chord chart, leaving its words,
/// slides and order as they are: Match Chords to Shepherd…, for songs whose
/// stage display chords had drifted from the band's charts (edited by hand,
/// imported from elsewhere, or older than the chart).
///
/// Each part of the song is matched to the chart's part of the same name
/// (else the one sharing most words), as Screens would build it from the
/// chart today (ShepherdSongImport), and their words are lined up in order,
/// however either breaks them into lines. Each chart chord goes onto its word
/// in the song, as far into it as in the chart, and chords set by hand on
/// those lines are dropped: the chart wins. A line none of whose words the
/// chart has keeps its chords.
public enum ShepherdChordMatch {

    public struct Result: Sendable {
        public var presentation: Presentation
        /// Lines whose chords were changed.
        public var changedLines: Int
        /// Lines matched to the chart (changed or already right).
        public var matchedLines: Int
        /// Lines with words the chart doesn't have, left as they were.
        public var unmatchedLines: Int
        /// Those lines' words, "Verse 1 “words”".
        public var unmatchedWords: [String] = []
        /// Chords set by hand on matched lines, now Shepherd's.
        public var droppedHandEdits: Int
        /// A few changed lines, "Verse 1 “words”: 1 4 → 1 4 5".
        public var examples: [String]
        /// Words the song showed split in two that the chart writes as one
        /// ("faithful ness" → "faithfulness"), now joined.
        public var joinedWords: [String] = []
        /// Parts with chords and no words (an Intro, an Instrumental) whose
        /// chords became the chart's.
        public var chordOnlySlides: Int = 0
        /// Lines that had a space before the first word, after the last, or
        /// two between words, now with one.
        public var spacedLines: Int = 0

        public var changed: Bool {
            changedLines > 0 || droppedHandEdits > 0 || !joinedWords.isEmpty || chordOnlySlides > 0 || spacedLines > 0
        }
    }

    /// Words as compared: lower case, apostrophes dropped ("I’ll" and "Ill"
    /// are the same word, as an import without punctuation writes it), any
    /// other punctuation a space.
    public static func normalized(_ text: String) -> String {
        var out = ""
        for scalar in text.lowercased().unicodeScalars {
            if apostrophes.contains(scalar) { continue }
            out.unicodeScalars.append(CharacterSet.alphanumerics.contains(scalar) ? scalar : " ")
        }
        return out.split(separator: " ").joined(separator: " ")
    }

    private static let apostrophes = CharacterSet(charactersIn: "'’‘`")

    private static func isWordCharacter(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c.unicodeScalars.allSatisfy { apostrophes.contains($0) }
    }

    /// Where each word starts, in characters along the line.
    static func wordStarts(_ text: String) -> [(start: Int, length: Int)] {
        var words: [(start: Int, length: Int)] = []
        var start: Int?
        let chars = Array(text)
        for (index, c) in chars.enumerated() {
            if isWordCharacter(c) {
                if start == nil { start = index }
            } else if let s = start {
                words.append((s, index - s))
                start = nil
            }
        }
        if let s = start { words.append((s, chars.count - s)) }
        return words
    }

    /// `chords` placed along `from` moved onto `to`: each over the same word
    /// (by count) and as far into it, or as far past the line's last word.
    public static func moving(_ chords: [ChordPlacement], from: String, to: String) -> [ChordPlacement] {
        let source = wordStarts(from)
        let target = wordStarts(to)
        let length = to.count
        return chords.map { chord in
            var out = chord
            guard !source.isEmpty, !target.isEmpty else {
                out.column = min(max(0, chord.column), length)
                return out
            }
            // The word the chord sits on, or the last one starting before it.
            let word = source.lastIndex { $0.start <= chord.column } ?? 0
            let offset = chord.column - source[word].start
            let into = target[min(word, target.count - 1)]
            out.column = min(max(0, into.start + offset), length)
            return out
        }
    }

    /// One word of a section, where it sits.
    struct Word {
        var ref: ChordEdits.LineRef
        var start: Int
        var length: Int
        var text: String
    }

    static func words(of refs: [ChordEdits.LineRef]) -> [Word] {
        refs.flatMap { ref in
            let chars = Array(ref.text)
            return wordStarts(ref.text).map { w in
                Word(ref: ref, start: w.start, length: w.length,
                     text: normalized(String(chars[w.start ..< w.start + w.length])))
            }.filter { !$0.text.isEmpty }
        }
    }

    /// Longest common run of words, as pairs of indices (a into `a`, b into `b`).
    static func align(_ a: [String], _ b: [String]) -> [(Int, Int)] {
        guard !a.isEmpty, !b.isEmpty else { return [] }
        var table = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var pairs: [(Int, Int)] = []
        var i = 0, j = 0
        while i < a.count, j < b.count {
            if a[i] == b[j] { pairs.append((i, j)); i += 1; j += 1 }
            else if table[i + 1][j] >= table[i][j + 1] { i += 1 } else { j += 1 }
        }
        return pairs
    }

    private static func sectionLines(_ presentation: Presentation) -> [(name: String, refs: [ChordEdits.LineRef])] {
        var order: [String] = []
        var groups: [String: [ChordEdits.LineRef]] = [:]
        // Each section once: its first slides' lines, as a part is written
        // once whatever the order repeats.
        var seen = Set<String>()
        for ref in ChordEdits.lines(of: presentation) {
            let id = "\(ref.section)|\(ref.text)|\(ref.occurrence)"
            guard seen.insert(id).inserted else { continue }
            if groups[ref.section] == nil { order.append(ref.section) }
            groups[ref.section, default: []].append(ref)
        }
        return order.map { ($0, groups[$0] ?? []) }
    }

    /// `song` with the chords of `chart` (ShepherdSongImport.presentation of
    /// its Shepherd song): section by section, the song's words matched to
    /// the chart's in order, whatever lines they are broken into, and each
    /// chart chord moved onto its word.
    /// `keepingWords`: only chords change, not a letter or a space: a word
    /// the song shows split in two stays split, "2 bars" stays written.
    public static func matching(
        _ original: Presentation, to chart: Presentation, keepingWords: Bool = false
    ) -> Result {
        let (spaced, spacedLines) = keepingWords ? (original, 0) : tidyingSpaces(original)
        let (song, joinedWords) = keepingWords ? (spaced, []) : joiningSplitWords(spaced, as: chart)
        let chartSections: [(name: String, words: [Word], refs: [ChordEdits.LineRef])] =
            sectionLines(chart).map { (name: $0.name, words: words(of: $0.refs), refs: $0.refs) }
        var result = song
        var changed = 0, matched = 0, unmatched = 0
        var examples: [String] = []
        var unmatchedWords: [String] = []
        var decided = Set<String>()

        typealias ChartPart = (name: String, words: [Word], refs: [ChordEdits.LineRef])
        func lineID(_ ref: ChordEdits.LineRef) -> String { "\(ref.slideID)|\(ref.objectID)|\(ref.line)" }

        /// The song's `mine` words lined up with `part`'s: the chart chords
        /// moved onto the song's lines, and which song lines had a word
        /// lined up. Nil when they share too few words to be the same words.
        typealias Placed = (wanted: [String: [ChordPlacement]], lines: Set<String>, strong: Set<String>,
                            coverage: [String: Double])
        func place(_ mine: [Word], on part: ChartPart) -> Placed? {
            let pairs = align(mine.map(\.text), part.words.map(\.text))
            guard !pairs.isEmpty, pairs.count * 2 >= mine.count || pairs.count * 2 >= part.words.count
            else { return nil }
            var chartToMine: [Int: Int] = [:]
            for (m, c) in pairs { chartToMine[c] = m }
            // One word on each side between two that line up is the same
            // word written another way ("heav'nly", "heavenly"): its chord
            // stays on it rather than moving on to the next word.
            let bounds = [(-1, -1)] + pairs + [(mine.count, part.words.count)]
            for (a, b) in zip(bounds, bounds.dropFirst()) where b.0 - a.0 == 2 && b.1 - a.1 == 2 {
                chartToMine[a.1 + 1] = a.0 + 1
            }
            var wanted: [String: [ChordPlacement]] = [:]
            let byLine = Dictionary(grouping: part.words.indices, by: { lineID(part.words[$0].ref) })
            for ref in part.refs {
                let indices = byLine[lineID(ref)] ?? []
                guard !indices.isEmpty else { continue }
                for chord in ChordEdits.chords(at: ref, in: chart) {
                    // A chord in the gap before a word ("freedom [4/6] Your
                    // stripes") is that word's: the song may break the line
                    // there, and the chord belongs at the start of the next
                    // line, not the end of this one. Past the line's last
                    // word it stays at the end.
                    let inWord = indices.last { part.words[$0].start <= chord.column }
                        .map { chord.column < part.words[$0].start + part.words[$0].length } ?? false
                    let nextWord = indices.first { part.words[$0].start > chord.column }
                    let gap = !inWord && nextWord != nil
                    let onWord = gap ? nextWord! : (indices.last { part.words[$0].start <= chord.column } ?? indices[0])
                    let offset = gap ? 0 : chord.column - part.words[onWord].start
                    // A chord over a word the song lacks ("Ho-ly" where the
                    // song has "Holy") stays on its line: the next word both
                    // have on that line, else the last before it on that line.
                    let sameLine = Set(indices)
                    let after = (onWord ..< part.words.count).filter { chartToMine[$0] != nil }
                    let before = (0 ..< onWord).reversed().filter { chartToMine[$0] != nil }
                    // A chart line with none of its words in the song (a
                    // repeat the song shows fewer times) isn't in it: its
                    // chords go nowhere, rather than piling up on the nearest
                    // word ("1 6m7 1/3 42 1 6m7 …" over "to me").
                    guard let pick = after.first(where: sameLine.contains) ?? before.first(where: sameLine.contains),
                          let target = chartToMine[pick]
                    else { continue }
                    // Moved back onto an earlier word: to its end, not its start.
                    let movedBack = pick < onWord
                    let word = mine[target]
                    var column = movedBack
                        ? min(word.start + word.length, word.ref.text.count)
                        : min(max(0, word.start + offset), word.ref.text.count)
                    // A chord after the chart line's last word stays after
                    // that word where the song runs on into the next line's
                    // words ("of Jesus [1]" then "Over every heart"): short of
                    // the next word, not over it.
                    if !movedBack, offset >= part.words[pick].length,
                       let next = mine.first(where: { lineID($0.ref) == lineID(word.ref) && $0.start > word.start }) {
                        column = max(word.start + word.length, min(column, next.start - 1))
                    }
                    wanted[lineID(word.ref), default: []]
                        .append(ChordPlacement(line: word.ref.line, column: column, symbol: chord.symbol))
                }
            }
            // Lines at least half of whose words line up: a line sharing
            // only "You" and "me" with this part is only weakly its.
            let perLine = Dictionary(grouping: mine.indices, by: { lineID(mine[$0].ref) }).mapValues(\.count)
            let aligned = Dictionary(grouping: pairs.map { lineID(mine[$0.0].ref) }, by: { $0 }).mapValues(\.count)
            let strong = Set(aligned.filter { id, count in count * 2 >= (perLine[id] ?? 0) }.keys)
            let coverage = aligned.mapValues(Double.init).merging(perLine.mapValues(Double.init)) { $0 / max($1, 1) }
            return (wanted, Set(aligned.keys), strong, coverage)
        }

        /// The chart part `mine` lines up with best. Among parts that fit
        /// equally (a bridge the chart writes four times, with other chords
        /// each time), the first one no earlier part of the song took: the
        /// song's second "I have decided" gets the chart's second.
        var taken = Set<String>()
        // The chart part each part of the song was matched to, by name.
        var lastClaim: String?
        var partOf: [String: String] = [:]
        func baseName(_ name: String) -> String {
            normalized(name.replacingOccurrences(of: #"\s*\(\d+\)$"#, with: "", options: .regularExpression))
        }
        func best(_ mine: [Word], in pool: [ChartPart], claim: Bool = false) -> Placed? {
            let fits = pool.compactMap { part -> (name: String, score: Int, placed: Placed)? in
                guard let placed = place(mine, on: part) else { return nil }
                return (part.name, placed.lines.count, placed)
            }
            guard let top = fits.map(\.score).max(), let first = fits.first(where: { $0.score == top }) else { return nil }
            // Only the same part written again ("Bridge", "Bridge (3)").
            let tied = fits.filter { $0.score == top && baseName($0.name) == baseName(first.name) }
            let pick = tied.first { !taken.contains($0.name) } ?? first
            if claim {
                taken.insert(pick.name)
                lastClaim = pick.name
            }
            return pick.placed
        }

        var wantedAll: [String: [ChordPlacement]] = [:]
        var matchedLines = Set<String>()
        let parts = chartSections.filter { !$0.words.isEmpty }
        for whole in sectionLines(song) {
            // "let ring" and "2 bars" are for the band, not words to line up.
            let section = (name: whole.name, refs: whole.refs.filter { !isBarCount($0.text) })
            let mine = words(of: section.refs)
            guard !mine.isEmpty else { continue }
            // First the chart's part of the same name, else any part.
            let named = parts.filter { normalized($0.name) == normalized(section.name) }
            var sectionMatched = Set<String>()
            var weak = Set<String>()
            lastClaim = nil
            defer { if let lastClaim { partOf[section.name] = lastClaim } }
            if let placed = best(mine, in: named.isEmpty ? parts : named, claim: true)
                ?? (named.isEmpty ? nil : best(mine, in: parts, claim: true)) {
                wantedAll.merge(placed.wanted) { $0 + $1 }
                sectionMatched.formUnion(placed.lines)
                weak = placed.lines.subtracting(placed.strong)
            }
            // Then each run of lines still unmatched, against every part: a
            // verse Screens shows as one that the chart writes as two, words
            // the chart keeps in another part.
            var run: [ChordEdits.LineRef] = []
            func flush() {
                defer { run = [] }
                let runWords = words(of: run)
                guard !runWords.isEmpty, let placed = best(runWords, in: parts) else { return }
                wantedAll.merge(placed.wanted) { $0 + $1 }
                sectionMatched.formUnion(placed.lines)
            }
            for ref in section.refs {
                if sectionMatched.contains(lineID(ref)) { flush() } else { run.append(ref) }
            }
            flush()
            // A line the part matched only weakly (a chorus line sharing
            // "You" and "me" with the post-chorus it was matched with) takes
            // the chords of a part that has it whole, when one does.
            for ref in section.refs where weak.contains(lineID(ref)) {
                let id = lineID(ref)
                let lineWords = words(of: [ref])
                // Most of its words, not just half: a verse the chart
                // doesn't have shares half its words with many a part.
                guard !lineWords.isEmpty, let placed = best(lineWords, in: parts),
                      (placed.coverage[id] ?? 0) >= 0.75 else { continue }
                wantedAll[id] = placed.wanted[id] ?? []
            }
            matchedLines.formUnion(sectionMatched)

            for ref in section.refs {
                let id = lineID(ref)
                guard sectionMatched.contains(id) else {
                    if !normalized(ref.text).isEmpty {
                        unmatched += 1
                        unmatchedWords.append("\(ref.section.isEmpty ? "" : ref.section + " ")“\(ref.text.trimmingCharacters(in: .whitespaces))”")
                    }
                    continue
                }
                matched += 1
                decided.insert("\(ref.section)|\(ref.text)|\(ref.occurrence)")
                let target = (wantedAll[id] ?? []).sorted { $0.column < $1.column }
                // Every slide showing these words gets the same chords.
                let copies = ChordEdits.lines(of: result).filter {
                    $0.section == ref.section && $0.text == ref.text && $0.occurrence == ref.occurrence
                }
                for copy in copies {
                    let current = ChordEdits.chords(at: copy, in: result)
                    let placed = target.map { ChordPlacement(line: copy.line, column: $0.column, symbol: $0.symbol) }
                    guard current.map({ "\($0.column):\($0.symbol)" }) != placed.map({ "\($0.column):\($0.symbol)" })
                    else { continue }
                    if copy.slideID == ref.slideID {
                        changed += 1
                        if examples.count < 6 {
                            let before = current.map(\.symbol).joined(separator: " ")
                            let after = placed.map(\.symbol).joined(separator: " ")
                            let label = ref.section.isEmpty ? "" : "\(ref.section) "
                            examples.append("\(label)“\(ref.text.trimmingCharacters(in: .whitespaces))”: \(before.isEmpty ? "none" : before) → \(after.isEmpty ? "none" : after)")
                        }
                    }
                    result = ChordEdits.settingChords(placed, at: copy, in: result)
                }
            }
        }
        // Parts with chords and no words take the chart's chord rows.
        let chordOnly = matchingChordOnlySlides(result, to: chart, partOf: partOf, keepingWords: keepingWords)
        result = chordOnly.presentation
        examples += chordOnly.examples.prefix(max(0, 8 - examples.count))
        // Hand-set chords on the lines the chart now decides go: kept, they
        // would come back over Shepherd's on the next rebuild.
        var dropped = 0
        if let edits = result.chordEdits {
            let kept = edits.filter {
                !decided.contains("\($0.section)|\($0.text)|\($0.occurrence)")
                    && !(chordOnly.sections.contains($0.section) && normalized($0.text).isEmpty)
            }
            dropped = edits.count - kept.count
            result.chordEdits = kept.isEmpty ? nil : kept
        }
        return Result(
            presentation: result, changedLines: changed, matchedLines: matched, unmatchedLines: unmatched,
            unmatchedWords: unmatchedWords, droppedHandEdits: dropped, examples: examples,
            joinedWords: joinedWords, chordOnlySlides: chordOnly.changed, spacedLines: spacedLines)
    }

    // MARK: Following the chart

    /// `song` with its chords back on its chart's words, as Screens does on
    /// its own after a song is edited and on every Shepherd check: words cut
    /// from one slide and pasted on another, or typed over, leave their
    /// chords behind, and an edited song no longer takes the chart whole.
    /// A song still as Shepherd imported it is put right too: one imported
    /// by an earlier Screens can lack chords that one left out of the chart
    /// (a row above a part's first words, "2madd4"), and its chart hasn't
    /// changed, so nothing else would ever add them.
    /// Only chords change, never its words or slides. Kept as they are: a
    /// line whose chords were set by hand, and a line that already reads as
    /// the chart does. Nil when there is nothing to put back.
    public static func following(_ song: Presentation, chart: Presentation) -> Presentation? {
        // Chords written as letters in another key aren't the song's.
        if let mine = song.musicKey, let theirs = chart.musicKey, mine != theirs, !numbered(chart) { return nil }
        var next = matching(song, to: chart, keepingWords: true).presentation
        next = keeping(linesReadingAs(chart, in: song), of: song, in: next)
        next.chordEdits = song.chordEdits
        next = ChordEdits.applying(next)
        return next.slides == song.slides ? nil : next
    }

    /// Every chord a number ("6m7", "4/6", "b7maj7"), the same in any key.
    private static func numbered(_ song: Presentation) -> Bool {
        song.slides.allSatisfy { slide in
            slide.objects.allSatisfy { object in (object.chords ?? []).allSatisfy { isNumbered($0.symbol) } }
        }
    }

    /// False for a chord with a letter for its root; a flat before a number
    /// ("b3") is no letter.
    static func isNumbered(_ symbol: String) -> Bool {
        let root = symbol.drop { !$0.isLetter && !$0.isNumber }
        guard let first = root.first, first.isLetter else { return true }
        return first == "b" && root.dropFirst().first?.isNumber == true
    }

    private static func lineID(_ ref: ChordEdits.LineRef) -> String { "\(ref.slideID)|\(ref.objectID)|\(ref.line)" }

    /// `next` with `lines` as `song` has them. A chord one of them ends on
    /// that the next line was given too (the chart has it between them) is
    /// shown once.
    private static func keeping(_ lines: Set<String>, of song: Presentation, in next: Presentation) -> Presentation {
        var result = next
        let refs = ChordEdits.lines(of: song)
        for ref in refs where lines.contains(lineID(ref)) {
            let own = ChordEdits.chords(at: ref, in: song)
            if own != ChordEdits.chords(at: ref, in: result) { result = ChordEdits.settingChords(own, at: ref, in: result) }
        }
        for (ref, after) in zip(refs, refs.dropFirst())
        where ref.section == after.section && lines.contains(lineID(ref)) && !lines.contains(lineID(after)) {
            let ending = Spelled(ref, in: song).ending
            let given = ChordEdits.chords(at: after, in: result)
            guard !ending.isEmpty, Spelled(after, in: song).leading != ending,
                  Array(Spelled(after, in: result).leading.prefix(ending.count)) == ending else { continue }
            result = ChordEdits.settingChords(Array(given.dropFirst(ending.count)), at: after, in: result)
        }
        return result
    }

    /// A line as its letters, whatever its spaces, hyphens and capitals, and
    /// each chord by how many of them come before it.
    private struct Spelled {
        var letters: [Character] = []
        /// Letter counts where a word starts.
        var starts = Set<Int>()
        var chords: [Int: [String]] = [:]

        init(_ ref: ChordEdits.LineRef, in song: Presentation) {
            var before = [0]
            var inWord = false
            for c in ref.text {
                if c.isLetter || c.isNumber {
                    if !inWord { starts.insert(letters.count) }
                    inWord = true
                    letters += Array(String(c).lowercased())
                } else if !c.unicodeScalars.allSatisfy({ apostrophes.contains($0) }) {
                    inWord = false
                }
                before.append(letters.count)
            }
            for chord in ChordEdits.chords(at: ref, in: song) {
                chords[before[min(max(0, chord.column), before.count - 1)], default: []].append(chord.symbol)
            }
        }

        var leading: [String] { chords[0] ?? [] }
        var ending: [String] { letters.isEmpty ? [] : chords[letters.count] ?? [] }
    }

    /// The song's lines whose chords already are the chart's for those
    /// words, however either breaks its lines: the same words in the part of
    /// the same name, or in any part when that one doesn't have them.
    private static func linesReadingAs(_ chart: Presentation, in song: Presentation) -> Set<String> {
        /// A part of the chart run together.
        struct Run {
            var letters: [Character] = []
            var starts = Set<Int>()
            /// Chords within a line, and those before its first word.
            var chords: [Int: [String]] = [:]
            /// Chords after a line's last word.
            var endings: [Int: [String]] = [:]
            var breaks = Set<Int>()
        }
        let parts: [(name: String, run: Run)] = sectionLines(chart).map { section in
            var run = Run()
            for ref in section.refs {
                let line = Spelled(ref, in: chart)
                guard !line.letters.isEmpty else { continue }
                let base = run.letters.count
                run.letters += line.letters
                run.starts.formUnion(line.starts.map { $0 + base })
                for (at, symbols) in line.chords where at < line.letters.count { run.chords[base + at] = symbols }
                if !line.ending.isEmpty { run.endings[run.letters.count] = line.ending }
                run.breaks.insert(run.letters.count)
            }
            run.starts.insert(run.letters.count)
            return (normalized(section.name), run)
        }
        func places(_ letters: [Character], in run: Run) -> [Int] {
            guard letters.count <= run.letters.count else { return [] }
            return run.starts.sorted().filter { at in
                at + letters.count <= run.letters.count && run.starts.contains(at + letters.count)
                    && run.letters[at ..< at + letters.count].elementsEqual(letters)
            }
        }
        /// The words at `at`, with the line before's last chords and the
        /// line after's first.
        func reads(_ line: Spelled, at: Int, in run: Run, before: [String], after: [String]) -> Bool {
            let count = line.letters.count
            for i in 1 ..< max(count, 2) where i < count {
                guard (line.chords[i] ?? []) == (run.endings[at + i] ?? []) + (run.chords[at + i] ?? []) else { return false }
            }
            let leading = run.chords[at] ?? [], all = (run.endings[at] ?? []) + leading
            guard line.leading == leading || line.leading == all || before + line.leading == all else { return false }
            let end = at + count
            let own = run.endings[end] ?? [], here = own + (run.chords[end] ?? [])
            return line.ending == own || line.ending + after == here
        }

        var out = Set<String>()
        for section in sectionLines(song) {
            let lines = section.refs.map { Spelled($0, in: song) }
            let named = parts.filter { $0.name == normalized(section.name) }.map(\.run)
            for (i, line) in lines.enumerated() where !line.letters.isEmpty {
                let before = i > 0 ? lines[i - 1].ending : []
                let after = i + 1 < lines.count ? lines[i + 1].leading : []
                let same = lines.indices.filter { lines[$0].letters == line.letters }
                let inNamed = named.flatMap { run in places(line.letters, in: run).map { (run, $0) } }
                let right: Bool
                if !inNamed.isEmpty {
                    if inNamed.count == same.count, let nth = same.firstIndex(of: i) {
                        right = reads(line, at: inNamed[nth].1, in: inNamed[nth].0, before: before, after: after)
                    } else if line.chords.isEmpty {
                        // No chords: right only if the chart never has any there.
                        right = inNamed.allSatisfy { reads(line, at: $0.1, in: $0.0, before: before, after: after) }
                    } else {
                        right = inNamed.contains { reads(line, at: $0.1, in: $0.0, before: before, after: after) }
                    }
                } else {
                    right = !line.chords.isEmpty && parts.contains { part in
                        places(line.letters, in: part.run).contains {
                            reads(line, at: $0, in: part.run, before: before, after: after)
                        }
                    }
                }
                guard right else { continue }
                // Every slide showing these words.
                let ref = section.refs[i]
                for copy in ChordEdits.lines(of: song)
                where copy.section == ref.section && copy.text == ref.text && copy.occurrence == ref.occurrence {
                    out.insert(lineID(copy))
                }
            }
        }
        return out
    }

    // MARK: Spaces

    /// The song with each line's words one space apart, and none before the
    /// first or after the last (left by older imports where a chord sat
    /// between spaces, "You [1] Jesus"). Each chord stays on its letter; one
    /// that was in a gap goes onto the word after it.
    public static func tidyingSpaces(_ song: Presentation) -> (Presentation, Int) {
        var result = song
        var count = 0
        for s in result.slides.indices {
            for o in result.slides[s].objects.indices where result.slides[s].objects[o].objectKind == .text {
                var object = result.slides[s].objects[o]
                let tidied = ChordMath.tidiedSpaces(object.text, chords: object.chords ?? [])
                guard tidied.text != object.text else { continue }
                count += zip(object.text.components(separatedBy: "\n"), tidied.text.components(separatedBy: "\n"))
                    .filter { $0 != $1 }.count
                object.text = tidied.text
                object.chords = tidied.chords.isEmpty ? nil : tidied.chords
                result.slides[s].objects[o] = object
            }
        }
        return (result, count)
    }

    // MARK: Words split in two

    /// The song with each word it shows split in two ("faithful ness",
    /// "Halle lujah", from charts that break a word around a chord) joined
    /// where the chart has the whole word and not one of the pieces. Chords
    /// after the join move back with their letters.
    static func joiningSplitWords(_ song: Presentation, as chart: Presentation) -> (Presentation, [String]) {
        var chartWords = Set<String>()
        for ref in ChordEdits.lines(of: chart) {
            for word in normalized(ref.text).split(separator: " ") { chartWords.insert(String(word)) }
        }
        var result = song
        var joined: [String] = []
        for s in result.slides.indices {
            for o in result.slides[s].objects.indices where result.slides[s].objects[o].objectKind == .text {
                var object = result.slides[s].objects[o]
                var lines = object.text.components(separatedBy: "\n")
                var chords = object.chords ?? []
                var touched = false
                for l in lines.indices {
                    var changedLine = true
                    while changedLine {
                        changedLine = false
                        let chars = Array(lines[l])
                        let words = wordStarts(lines[l])
                        for i in words.indices.dropLast() {
                            let a = words[i], b = words[i + 1]
                            let gap = chars[(a.start + a.length) ..< b.start]
                            guard !gap.isEmpty, gap.allSatisfy({ $0 == " " }) else { continue }
                            let first = normalized(String(chars[a.start ..< a.start + a.length]))
                            let second = normalized(String(chars[b.start ..< b.start + b.length]))
                            guard chartWords.contains(first + second),
                                  !chartWords.contains(first) || !chartWords.contains(second)
                            else { continue }
                            let cut = gap.count, end = a.start + a.length
                            joined.append(String(chars[a.start ..< b.start + b.length]))
                            lines[l] = String(chars[..<end]) + String(chars[b.start...])
                            for c in chords.indices where chords[c].line == l && chords[c].column >= end {
                                chords[c].column = max(end, chords[c].column - cut)
                            }
                            changedLine = true
                            touched = true
                            break
                        }
                    }
                }
                guard touched else { continue }
                object.text = lines.joined(separator: "\n")
                object.chords = chords.isEmpty ? nil : chords
                result.slides[s].objects[o] = object
            }
        }
        return (result, joined)
    }

    // MARK: Parts with chords only

    /// A part's words that only count bars or beats ("1 bar", "(2 bars)")
    /// or say "let ring", as a chart writes beside a part's chords.
    static func isBarCount(_ text: String) -> Bool {
        let lines = text.components(separatedBy: "\n").map(normalized).filter { !$0.isEmpty }
        return !lines.isEmpty && lines.allSatisfy {
            $0.range(of: #"^(\d+|one|two|three|four|half)( \d+)? (bar|bars|beat|beats)$|^let (it )?ring$"#, options: .regularExpression) != nil
        }
    }

    /// Each song slide with no words in a part the chart writes as chords
    /// alone (Intro, Instrumental, Turnaround) shows the chart's chord rows
    /// for that part: the first such slide the chart's first, and so on.
    static func matchingChordOnlySlides(
        _ song: Presentation, to chart: Presentation, partOf: [String: String] = [:], keepingWords: Bool = false
    ) -> (presentation: Presentation, changed: Int, examples: [String], sections: Set<String>) {
        func name(_ slide: Slide, in p: Presentation) -> String {
            let names = Dictionary((p.sections ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
            return slide.sectionId.flatMap { names[$0] } ?? ""
        }
        func wordless(_ slide: Slide) -> Bool {
            slide.objects.filter { $0.objectKind == .text }.allSatisfy { normalized($0.text).isEmpty || isBarCount($0.text) }
        }
        var rows: [String: [SlideObject]] = [:]
        for slide in chart.slides where wordless(slide) {
            guard let object = ChordEdits.lyricObject(of: slide), !(object.chords ?? []).isEmpty else { continue }
            rows[normalized(name(slide, in: chart)), default: []].append(object)
        }
        var result = song
        var changed = 0
        var examples: [String] = []
        var sections = Set<String>()
        var used: [String: Int] = [:]
        // The chart's slides in order, for a part the song names otherwise
        // (its "Turnaround" is the chart's "Refrain"): the chart's wordless
        // part between the parts the song's words around it match.
        let chartOrder = chart.slides.map { (name: name($0, in: chart), slide: $0) }
        var usedByPlace = Set<Int>()
        let songNames = Set(result.slides.map { normalized(name($0, in: result)) })
        func byPlace(_ s: Int) -> SlideObject? {
            let before = result.slides[..<s].last { !wordless($0) }.map { name($0, in: result) }
            let after = result.slides[(s + 1)...].first { !wordless($0) }.map { name($0, in: result) }
            guard let previous = before.flatMap({ partOf[$0] }),
                  let from = chartOrder.lastIndex(where: { $0.name == previous }) else { return nil }
            // Words on both sides: a part at the song's very end has no
            // place in the chart to be sure of.
            guard let next = after.flatMap({ partOf[$0] }),
                  let until = chartOrder.indices.first(where: { $0 > from && chartOrder[$0].name == next }),
                  from + 1 < until else { return nil }
            for index in (from + 1) ..< until where !usedByPlace.contains(index) && wordless(chartOrder[index].slide)
                && !songNames.contains(normalized(chartOrder[index].name)) {
                guard let object = ChordEdits.lyricObject(of: chartOrder[index].slide), !(object.chords ?? []).isEmpty
                else { continue }
                usedByPlace.insert(index)
                return object
            }
            return nil
        }
        for s in result.slides.indices where wordless(result.slides[s]) {
            let section = name(result.slides[s], in: result)
            let key = normalized(section)
            guard !key.isEmpty else { continue }
            let want: SlideObject
            if let parts = rows[key] {
                let index = used[key, default: 0]
                used[key] = index + 1
                guard index < parts.count else { continue }
                want = parts[index]
            } else if let placed = byPlace(s) {
                want = placed
            } else {
                continue
            }
            let symbols = { (o: SlideObject?) in
                (o?.chords ?? []).sorted { ($0.line, $0.column) < ($1.line, $1.column) }
                    .map { "\($0.line):\($0.column):\($0.symbol)" }
            }
            // A bar count ("[4]  (1 bar)") shows its chords, not its words.
            let wantText = isBarCount(want.text) ? "" : want.text
            let current = ChordEdits.lyricObject(of: result.slides[s])
            // Words of its own ("2 bars", "let ring") are kept as they are.
            // Rows of chords alone are lines with nothing on them.
            let ownWords = [wantText, current?.text ?? ""].contains {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            if keepingWords, ownWords { continue }
            guard symbols(current) != symbols(want) || (current?.text ?? "") != wantText else { continue }
            if let current, let o = result.slides[s].objects.firstIndex(where: { $0.id == current.id }) {
                result.slides[s].objects[o].text = wantText
                result.slides[s].objects[o].chords = want.chords
            } else {
                var object = want
                object.text = wantText
                object.id = UUID().uuidString
                result.slides[s].objects.insert(object, at: 0)
            }
            changed += 1
            sections.insert(section)
            let before = (current?.chords ?? []).map(\.symbol).joined(separator: " ")
            let after = (want.chords ?? []).map(\.symbol).joined(separator: " ")
            examples.append("\(section): \(before.isEmpty ? "none" : before) → \(after)")
        }
        return (result, changed, examples, sections)
    }
}
