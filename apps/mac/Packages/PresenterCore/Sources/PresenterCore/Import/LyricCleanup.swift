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
        text = text.replacingOccurrences(of: #"(?<![\p{L}\p{N}])[/|\\%]+(?![\p{L}\p{N}])"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(
            of: #"(?i)\(?\s*\b(?:x\s?\d+|\d+\s?x)\b\s*\)?"#, with: " ", options: .regularExpression)

        // A number written with a hyphen ("ninety-[1]nine") is one word with
        // its hyphen, not a word split for the chord: held as a no-break
        // hyphen until the splits are joined.
        let chordRun = #"[\#(markerClass)]*"#
        text = text.replacingOccurrences(
            of: #"(?i)\b(twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety)(\#(chordRun))-(\#(chordRun))(one|two|three|four|five|six|seven|eight|nine)\b"#,
            with: "$1$2\u{2011}$3$4", options: .regularExpression)

        // Word splits first, so they aren't taken for dashes: "ever- more"
        // and "ever -more" anywhere; "vic - tory" only in a chart.
        let letter = #"[\p{L}\#(markerClass)]"#
        if isChart {
            // A split word with its chords beside the dash ("moun  [C]- tain",
            // "Ho [F]-  [G]ly"): the syllables joined and the chords kept
            // between them, not "moun tain" with a space in the word.
            // Only with a chord beside the dash: the rules below join the rest,
            // and leave "Spirit-filled" whole.
            let some = #"[\#(markerClass)]+"#, any = #"[\#(markerClass)]*"#
            // A syllable held over chords ("Glo [1]- [2m]- [5]ria"): the
            // dashes between its chords go first, so it reads as one split.
            let held = #"([\#(markerClass)])[ ]*[-–—][ ]*([\#(markerClass)])[ ]*([-–—])"#
            while let range = text.range(of: held, options: .regularExpression) {
                text = text.replacingCharacters(
                    in: range, with: text[range].replacingOccurrences(of: held, with: "$1$2$3", options: .regularExpression))
            }
            for (before, after) in [(some, any), (any, some)] {
                text = text.replacingOccurrences(
                    of: #"(?<=\p{L})[ ]*(\#(before))[ ]*[-–—][ ]*(\#(after))[ ]*(?=\p{L})"#,
                    with: "$1$2", options: .regularExpression)
            }
        }
        text = text.replacingOccurrences(of: #"(?<=\#(letter))-[ ]+(?=\#(letter))"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?<=\#(letter))[ ]+-(?=\#(letter))"#, with: "", options: .regularExpression)
        if isChart {
            text = text.replacingOccurrences(
                of: #"(?<=\#(letter))[ ]+[-–—][ ]+(?=\#(letter))"#, with: "", options: .regularExpression)
        }

        if removePunctuation {
            text = String(String.UnicodeScalarView(text.unicodeScalars.filter { !punctuation.contains($0) }))
            // En and em dashes are always punctuation; a hyphen is unless
            // it joins two parts of one word.
            text = text.replacingOccurrences(of: "[–—]", with: " ", options: .regularExpression)
            text = text.replacingOccurrences(of: "-{2,}", with: " ", options: .regularExpression)
            let wordPart = #"[\p{L}\p{N}\#(markerClass)]"#
            text = text.replacingOccurrences(
                of: #"(?<!\#(wordPart))-|-(?!\#(wordPart))"#, with: " ", options: .regularExpression)
        }
        text = text.replacingOccurrences(of: "\u{2011}", with: "-")
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        // A chord between spaces ("You [1] Jesus", "[Db] Oh God", "Jesus [1]")
        // would leave two spaces, or one before the first word or after the
        // last, once it comes out: it goes onto the next word instead, or
        // after the last one, with one space between the words.
        let chord = "[\(markerClass)]"
        text = text.replacingOccurrences(of: "(?<=\(chord)) +(?=\(chord))", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: " (\(chord)+) ", with: " $1", options: .regularExpression)
        text = text.replacingOccurrences(of: "^(\(chord)+) ", with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: " (\(chord)+)$", with: "$1", options: .regularExpression)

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

    private static let markerBase: UInt32 = 0xE000
    private static let markerClass = "\\x{E000}-\\x{E0FF}"
    private static func marker(_ index: Int) -> Character {
        Character(Unicode.Scalar(markerBase + UInt32(min(index, 255)))!)
    }
    private static func isMarker(_ scalar: Unicode.Scalar) -> Bool {
        (markerBase...markerBase + 255).contains(scalar.value)
    }
}
