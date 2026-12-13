import Foundation

/// Tidies imported song text for slides: words a chart split for chord
/// placement joined back ("vic - [G]tory" → "victory"), lines that are only
/// chords, bar marks or repeat signs dropped, and (unless the church turns it
/// off) no punctuation — chords stay on the letters they belong to.
///
/// Every lyrics import goes through here: Shepherd, SongSelect files, pasted
/// lyrics, chord charts and PDFs. Songs already in the library are never
/// cleaned again.
public enum LyricCleanup {

    /// Characters removed from lyrics. Apostrophes stay ("God's", "'Cause",
    /// "singin'"), and so do hyphens inside a word ("twenty-two"); dashes
    /// used as punctuation are handled on their own.
    static let punctuation = CharacterSet(charactersIn: ".,;:!?¿¡\"“”„«»()[]{}…")

    /// Characters a chart can carry that take no space: zero-width spaces
    /// and joiners, word joiners, soft hyphens and byte-order marks. Pasted
    /// lyrics often have them ("this\u{200B} is"), and they show as a gap or
    /// split a word when the slide is laid out.
    static let invisible: Set<UInt32> = [0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF, 0x00AD]

    /// The line without its invisible characters, and with no-break spaces
    /// as plain spaces.
    static func visible(_ line: String) -> String {
        guard line.unicodeScalars.contains(where: { invisible.contains($0.value) || $0.value == 0xA0 }) else { return line }
        var out = String.UnicodeScalarView()
        for scalar in line.unicodeScalars where !invisible.contains(scalar.value) {
            out.append(scalar.value == 0xA0 ? " " : scalar)
        }
        return String(out)
    }

    /// One ChordPro line, cleaned; nil when nothing singable is left.
    ///
    /// - Parameters:
    ///   - removePunctuation: false keeps commas, periods, quotes and dashes.
    ///   - chart: whether the line comes from a chord chart, where " - "
    ///     between letters is a word split for a chord. Nil decides from the
    ///     line itself (a line with a chord is a chart line). In plain lyrics
    ///     " - " is a dash.
    public static func cleanLine(_ line: String, removePunctuation: Bool = true, chart: Bool? = nil) -> String? {
        let trimmed = visible(line).trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return "" }
        // Directives and section labels pass through untouched.
        if trimmed.hasPrefix("{") || Reflow.labelName(of: trimmed) != nil { return trimmed }
        if trimmed == "COLUMN_BREAK" || trimmed == "PAGE_BREAK" { return nil }

        // Swap each chord for a marker the text clean-up won't touch.
        var chords: [String] = []
        var marked = ""
        var rest = Substring(trimmed)
        while let open = rest.firstIndex(of: "[") {
            marked += rest[..<open]
            let after = rest.index(after: open)
            guard let close = rest[after...].firstIndex(of: "]") else {
                marked += rest[open...]
                rest = ""
                break
            }
            // A bracket left open before the next one ("[1/3 [4]"): the
            // chord up to the next bracket, then that one.
            if let reopen = rest[after..<close].firstIndex(of: "[") {
                if let token = cleanChordToken(String(rest[after..<reopen])) {
                    marked += String(marker(chords.count))
                    chords.append(token)
                } else {
                    marked += rest[open..<reopen]
                }
                rest = rest[reopen...]
                continue
            }
            let token = cleanChordToken(String(rest[after..<close]))
            if let token {
                marked += String(marker(chords.count))
                chords.append(token)
            }
            rest = rest[rest.index(after: close)...]
        }
        marked += rest
        let isChart = chart ?? !chords.isEmpty

        var text = marked
        // Drop bar lines, slashes and repeat signs left between chords.
        text = Rx.barMarks.replace(text, " ")
        text = Rx.repeats.replace(text, " ")

        // A number written with a hyphen ("ninety-[1]nine") is one word with
        // its hyphen, not a word split for the chord: held as a no-break
        // hyphen until the splits are joined.
        text = Rx.hyphenNumber.replace(text, "$1$2\u{2011}$3$4")

        // Word splits first, so they aren't taken for dashes: "ever- more"
        // and "ever -more" anywhere; "vic - tory" only in a chart.
        if isChart {
            // A split word with its chords beside the dash ("moun  [C]- tain",
            // "Ho [F]-  [G]ly"): the syllables joined and the chords kept
            // between them, not "moun tain" with a space in the word.
            // Only with a chord beside the dash: the rules below join the rest,
            // and leave "Spirit-filled" whole.
            // A syllable held over chords ("Glo [1]- [2m]- [5]ria"): the
            // dashes between its chords go first, so it reads as one split.
            while let range = Rx.held.firstRange(in: text) {
                text = text.replacingCharacters(in: range, with: Rx.held.replace(String(text[range]), "$1$2$3"))
            }
            for split in Rx.chordSplits {
                text = split.replace(text, "$1$2")
            }
        }
        text = Rx.dashThenSpace.replace(text, "")
        text = Rx.spaceThenDash.replace(text, "")
        if isChart {
            text = Rx.spacedDash.replace(text, "")
        }

        if removePunctuation {
            text = String(String.UnicodeScalarView(text.unicodeScalars.filter { !punctuation.contains($0) }))
            // En and em dashes are always punctuation; a hyphen is unless
            // it joins two parts of one word.
            text = Rx.longDash.replace(text, " ")
            text = Rx.dashRun.replace(text, " ")
            text = Rx.looseHyphen.replace(text, " ")
        }
        text = text.replacingOccurrences(of: "\u{2011}", with: "-")
        text = Rx.whitespace.replace(text, " ")
            .trimmingCharacters(in: .whitespaces)
        // A chord between spaces ("You [1] Jesus", "[Db] Oh God", "Jesus [1]")
        // would leave two spaces, or one before the first word or after the
        // last, once it comes out: it goes onto the next word instead, or
        // after the last one, with one space between the words.
        text = Rx.spaceBetweenChords.replace(text, "")
        text = Rx.chordBetweenSpaces.replace(text, " $1")
        text = Rx.chordAtStart.replace(text, "$1")
        text = Rx.chordAtEnd.replace(text, "$1")

        let words = text.unicodeScalars.filter { !isMarker($0) }
        guard String(String.UnicodeScalarView(words)).contains(where: { $0.isLetter || $0.isNumber }) else { return nil }

        var output = ""
        for scalar in text.unicodeScalars {
            if isMarker(scalar) {
                output += "[\(chords[Int(scalar.value - markerBase)])]"
            } else {
                output.unicodeScalars.append(scalar)
            }
        }
        return output
    }

    /// A whole song: every line cleaned, chord-only lines removed, and runs
    /// of blank lines collapsed. Text with any chord in it is read as a chart.
    public static func clean(_ text: String, removePunctuation: Bool = true) -> String {
        let rawLines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        let isChart = rawLines.contains { !ChordMath.extractLine($0).chords.isEmpty }
        var lines: [String] = []
        for raw in rawLines {
            guard let line = cleanLine(raw, removePunctuation: removePunctuation, chart: isChart) else { continue }
            if line.isEmpty, lines.last?.isEmpty ?? true { continue }
            lines.append(line)
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    /// Lines without chords, for matching lyrics to a chart.
    public static func matchKey(_ line: String) -> String {
        let plain = ChordMath.extractLine(line).text.lowercased()
        return plain.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init).joined()
    }

    /// A chord as the chart writes it, parentheses and all: "(4)", and
    /// "(1sus" … "1)" for chords in parentheses across two brackets, stay
    /// as they are, so the stage shows what the band reads.
    static func cleanChordToken(_ token: String) -> String? {
        let written = token.trimmingCharacters(in: .whitespaces)
        return ChordMath.isBracketChord(written) ? written : nil
    }

    /// The clean-up patterns, built once. Building one is slow (each
    /// \p{L} class makes ICU assemble a Unicode set), and every line of every
    /// song went through fifteen of them on each Shepherd check, on the main
    /// thread: the "main busy for 3 s" spells in the diagnostics log.
    private enum Rx {
        static let barMarks = Pattern(#"(?<![\p{L}\p{N}])[/|\\%]+(?![\p{L}\p{N}])"#)
        static let repeats = Pattern(#"(?i)\(?\s*\b(?:x\s?\d+|\d+\s?x)\b\s*\)?"#)
        static let hyphenNumber = Pattern(
            #"(?i)\b(twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety)(\#(chordRun))-(\#(chordRun))(one|two|three|four|five|six|seven|eight|nine)\b"#)
        static let held = Pattern(#"([\#(markerClass)])[ ]*[-–—][ ]*([\#(markerClass)])[ ]*([-–—])"#)
        static let chordSplits = [(some, any), (any, some)].map { before, after in
            Pattern(#"(?<=\p{L})[ ]*(\#(before))[ ]*[-–—][ ]*(\#(after))[ ]*(?=\p{L})"#)
        }
        static let dashThenSpace = Pattern(#"(?<=\#(letter))-[ ]+(?=\#(letter))"#)
        static let spaceThenDash = Pattern(#"(?<=\#(letter))[ ]+-(?=\#(letter))"#)
        static let spacedDash = Pattern(#"(?<=\#(letter))[ ]+[-–—][ ]+(?=\#(letter))"#)
        static let longDash = Pattern("[–—]")
        static let dashRun = Pattern("-{2,}")
        static let looseHyphen = Pattern(#"(?<!\#(wordPart))-|-(?!\#(wordPart))"#)
        static let whitespace = Pattern(#"\s+"#)
        static let spaceBetweenChords = Pattern("(?<=\(chord)) +(?=\(chord))")
        static let chordBetweenSpaces = Pattern(" (\(chord)+) ")
        static let chordAtStart = Pattern("^(\(chord)+) ")
        static let chordAtEnd = Pattern(" (\(chord)+)$")

        private static let chordRun = #"[\#(markerClass)]*"#
        private static let some = #"[\#(markerClass)]+"#
        private static let any = #"[\#(markerClass)]*"#
        private static let letter = #"[\p{L}\#(markerClass)]"#
        private static let wordPart = #"[\p{L}\p{N}\#(markerClass)]"#
        private static let chord = "[\(markerClass)]"
    }

    /// A compiled pattern, applied as String.replacingOccurrences(of:with:
    /// options: .regularExpression) would ($1 templates, whole string).
    struct Pattern: @unchecked Sendable {
        let regex: NSRegularExpression
        init(_ pattern: String) {
            do { regex = try NSRegularExpression(pattern: pattern) } catch {
                preconditionFailure("LyricCleanup pattern \(pattern): \(error)")
            }
        }
        func replace(_ text: String, _ template: String) -> String {
            regex.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
        }
        func firstRange(in text: String) -> Range<String.Index>? {
            regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)).flatMap { Range($0.range, in: text) }
        }
    }

    private static let markerBase: UInt32 = 0xE000
    private static let markerClass = "\\x{E000}-\\x{E0FF}"
    private static func marker(_ index: Int) -> Character {
        Character(Unicode.Scalar(markerBase + UInt32(min(index, 255)))!)
    }
    private static func isMarker(_ scalar: Unicode.Scalar) -> Bool {
        (markerBase...markerBase + 255).contains(scalar.value)
    }
}
