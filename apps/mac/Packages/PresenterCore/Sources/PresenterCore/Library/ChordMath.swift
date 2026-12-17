import Foundation

public enum ChordMath {

    public struct Symbol: Equatable, Sendable {
        public var root: String
        public var suffix: String
        public var bass: String?

        public init(root: String, suffix: String = "", bass: String? = nil) {
            self.root = root
            self.suffix = suffix
            self.bass = bass
        }

        public var formatted: String {
            root + suffix + (bass.map { "/" + $0 } ?? "")
        }
    }

    public static func parseSymbol(_ text: String) -> Symbol? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let match = symbolRegex.firstMatch(
            in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)
        ) else { return nil }
        func group(_ index: Int) -> String? {
            guard let range = Range(match.range(at: index), in: trimmed),
                  !trimmed[range].isEmpty else { return nil }
            return String(trimmed[range])
        }
        guard let root = group(1) else { return nil }
        return Symbol(root: root, suffix: group(2) ?? "", bass: group(3))
    }

    public static func isChordToken(_ text: String) -> Bool {
        parseSymbol(text) != nil
    }

    /// Whether the text between square brackets in a lyric line is a chord.
    /// A chord we can't transpose still counts: N.C., Hm, C7alt and
    /// Bbadd9(no3) belong on the stage display, never on the audience
    /// screens. But plain lyrics bracket other things too ("[x2]",
    /// "[Echo]", "[Men]"), so the bracket must read as a chord symbol or a
    /// Nashville number. A section label ("[Chorus]") isn't a chord, and a
    /// bracket with spaces only counts when it is a ChordPro annotation
    /// ("[*Repeat x2]").
    public static func isBracketChord(_ token: String) -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        if isChordToken(trimmed) { return true }
        if trimmed.hasPrefix("*") { return trimmed.count > 1 }
        // In parentheses, whole or opened or closed here: "(4)", "(1sus", "1)".
        let wrap = parenthesized(trimmed)
        if wrap.core != trimmed, !wrap.core.isEmpty { return isBracketChord(wrap.core) }
        guard !trimmed.contains(where: \.isWhitespace) else { return false }
        return Reflow.labelName(of: trimmed) == nil && readsAsChord(trimmed)
    }

    /// A root (a note letter, lowercase too, or a Nashville number) and then
    /// only what chord suffixes are made of.
    static func readsAsChord(_ token: String) -> Bool {
        if ["N.C.", "N.C", "NC"].contains(token.uppercased()) { return true }
        var rest = Substring(token)
        let accidentals: Set<Character> = ["#", "b", "♯", "♭"]
        func takeRoot() -> Bool {
            if let first = rest.first, accidentals.contains(first), rest.dropFirst().first?.isNumber == true {
                rest.removeFirst()
            }
            guard let first = rest.first else { return false }
            if "ABCDEFGHabcdefgh".contains(first) {
                rest.removeFirst()
                if let next = rest.first, accidentals.contains(next) { rest.removeFirst() }
                return true
            }
            if let degree = first.wholeNumberValue, (1...7).contains(degree) {
                rest.removeFirst()
                return true
            }
            return false
        }
        guard takeRoot() else { return false }
        // "madd" before "ma": "2madd4" is a minor with an added fourth.
        let words = ["madd", "maj", "min", "dim", "aug", "sus", "add", "alt", "dom", "omit", "mi", "ma", "no", "m", "M"]
        let marks: Set<Character> = ["(", ")", "+", "-", "#", "b", "♯", "♭", "°", "ø", "Δ", "^", ","]
        while let next = rest.first {
            if next.isNumber || marks.contains(next) {
                rest.removeFirst()
            } else if next == "/" {
                rest.removeFirst()
                if rest.first?.isNumber != true, !takeRoot() { return false }
            } else if let word = words.first(where: { rest.hasPrefix($0) }) {
                rest.removeFirst(word.count)
            } else {
                return false
            }
        }
        return true
    }

    public static func parseKey(_ key: String) -> (pitchClass: Int, isMinor: Bool)? {
        let trimmed = key.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first,
              let base = naturalPitchClasses[Character(first.uppercased())]
        else { return nil }
        var rest = String(trimmed.dropFirst())
        var pitch = base
        if rest.hasPrefix("#") { pitch += 1; rest.removeFirst() }
        else if rest.hasPrefix("b") { pitch -= 1; rest.removeFirst() }
        let mode = rest.lowercased()
        guard mode.isEmpty || mode == "m" || mode == "min" || mode == "minor"
        else { return nil }
        return ((pitch + 12) % 12, !mode.isEmpty)
    }

    public static func keyChoices(matching musicKey: String) -> [String] {
        let minor = parseKey(musicKey)?.isMinor ?? false
        let names = ["C", "Db", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]
        return minor ? names.map { $0 + "m" } : names
    }

    public static func hasChords(in presentation: Presentation) -> Bool {
        presentation.slides.contains { slide in
            slide.objects.contains { !($0.chords ?? []).isEmpty }
        }
    }

    public static func displayKey(playing playedKey: String, musicKey: String) -> String? {
        guard let played = parseKey(playedKey), let written = parseKey(musicKey) else { return nil }
        var pitch = played.pitchClass
        if played.isMinor != written.isMinor {
            pitch = (pitch + (played.isMinor ? 3 : 9)) % 12
        }
        return keyChoices(matching: musicKey).first { parseKey($0)?.pitchClass == pitch }
    }

    public static func transposeInterval(musicKey: String?, displayKey: String?) -> Int? {
        guard let source = musicKey.flatMap(parseKey),
              let target = displayKey.flatMap(parseKey)
        else { return nil }
        return (target.pitchClass - source.pitchClass + 12) % 12
    }

    /// A chord's parentheses apart from it: a "(" it opens with, and a ")"
    /// it closes with that isn't its own ("(4)", "(1sus", "1)", but not the
    /// ones in "5(4)").
    static func parenthesized(_ symbol: String) -> (lead: String, core: String, tail: String) {
        var core = Substring(symbol)
        var lead = "", tail = ""
        if core.hasPrefix("(") { core = core.dropFirst(); lead = "(" }
        let opens = core.filter { $0 == "(" }.count, closes = core.filter { $0 == ")" }.count
        if core.hasSuffix(")"), closes > opens { core = core.dropLast(); tail = ")" }
        return (lead, String(core), tail)
    }

    public static func display(
        _ symbol: String,
        musicKey: String?,
        displayKey: String?,
        notation: ChordNotation
    ) -> String {
        // A chord in parentheses is shown in them, the chord itself
        // transposed or numbered like any other.
        let wrap = parenthesized(symbol.trimmingCharacters(in: .whitespaces))
        if !(wrap.lead.isEmpty && wrap.tail.isEmpty), !wrap.core.isEmpty {
            return wrap.lead + display(wrap.core, musicKey: musicKey, displayKey: displayKey, notation: notation) + wrap.tail
        }
        // Annotations and symbols we can't read are shown as written, less
        // the ChordPro annotation mark.
        guard let parsed = parseSymbol(symbol) else {
            return symbol.hasPrefix("*") ? String(symbol.dropFirst()) : symbol
        }
        let interval = transposeInterval(musicKey: musicKey, displayKey: displayKey) ?? 0
        let keyName = displayKey ?? musicKey
        switch notation {
        case .chords:
            guard interval != 0, let keyName else { return parsed.formatted }
            return transpose(parsed, by: interval, spelledFor: keyName).formatted
        case .numbers, .numerals, .doReMi:

            guard let musicKey, let tonic = parseKey(musicKey) else {
                return display(symbol, musicKey: nil, displayKey: displayKey, notation: .chords)
            }
            return degreeNotation(parsed, tonic: tonic.pitchClass, notation: notation)
        }
    }

    public static func displayPlacements(
        _ chords: [ChordPlacement],
        musicKey: String?,
        displayKey: String?,
        notation: ChordNotation
    ) -> [ChordPlacement] {
        chords.map { placement in
            var out = placement
            out.symbol = display(
                placement.symbol,
                musicKey: musicKey, displayKey: displayKey, notation: notation
            )
            return out
        }
    }

    static func transpose(_ symbol: Symbol, by interval: Int, spelledFor keyName: String) -> Symbol {
        let sharps = prefersSharps(keyName)
        var out = symbol
        if let root = parseKey(symbol.root) {
            out.root = spell((root.pitchClass + interval) % 12, sharps: sharps)
        }
        if let bassText = symbol.bass, let bass = parseKey(bassText) {
            out.bass = spell((bass.pitchClass + interval) % 12, sharps: sharps)
        }
        return out
    }

    static func prefersSharps(_ keyName: String) -> Bool {
        if keyName.dropFirst().hasPrefix("#") { return true }
        if keyName.dropFirst().hasPrefix("b") { return false }
        guard let key = parseKey(keyName) else { return true }
        let majorTonic = key.isMinor ? (key.pitchClass + 3) % 12 : key.pitchClass
        return ![5, 10, 3, 8, 1, 6].contains(majorTonic) 
    }

    static func spell(_ pitchClass: Int, sharps: Bool) -> String {
        let sharpNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
        let flatNames = ["C", "Db", "D", "Eb", "E", "F", "Gb", "G", "Ab", "A", "Bb", "B"]
        return (sharps ? sharpNames : flatNames)[(pitchClass + 12) % 12]
    }

    static func degreeNotation(_ symbol: Symbol, tonic: Int, notation: ChordNotation) -> String {
        guard let root = parseKey(symbol.root) else { return symbol.formatted }
        let rootDegree = degree(of: root.pitchClass, tonic: tonic)
        let bassDegree = symbol.bass.flatMap(parseKey).map {
            degree(of: $0.pitchClass, tonic: tonic)
        }
        switch notation {
        case .numbers:
            var out = rootDegree.accidental + String(rootDegree.number) + symbol.suffix
            if let bassDegree { out += "/" + bassDegree.accidental + String(bassDegree.number) }
            return out
        case .numerals:
            let numerals = ["I", "II", "III", "IV", "V", "VI", "VII"]
            let minor = isMinorQuality(symbol.suffix)
            var numeral = numerals[rootDegree.number - 1]
            if minor { numeral = numeral.lowercased() }

            var out = rootDegree.accidental + numeral + strippingMinorMark(symbol.suffix)
            if let bassDegree {
                out += "/" + bassDegree.accidental + numerals[bassDegree.number - 1]
            }
            return out
        case .doReMi:
            var out = solfege(rootDegree) + symbol.suffix
            if let bassDegree { out += "/" + solfege(bassDegree) }
            return out
        case .chords:
            return symbol.formatted
        }
    }

    static func degree(of pitchClass: Int, tonic: Int) -> (number: Int, accidental: String) {
        let interval = (pitchClass - tonic + 12) % 12
        let majorScale = [0, 2, 4, 5, 7, 9, 11]
        if let index = majorScale.firstIndex(of: interval) {
            return (index + 1, "")
        }
        if interval == 6 { return (4, "#") }

        let upper = majorScale.firstIndex(where: { $0 > interval })! + 1
        return (upper, "b")
    }

    static func solfege(_ degree: (number: Int, accidental: String)) -> String {
        let natural = ["Do", "Re", "Mi", "Fa", "Sol", "La", "Ti"]
        let lowered = ["Do", "Ra", "Me", "Fa", "Se", "Le", "Te"]
        let raised = ["Di", "Ri", "Fi", "Fi", "Si", "Li", "Ti"]
        switch degree.accidental {
        case "b": return lowered[degree.number - 1]
        case "#": return raised[degree.number - 1]
        default: return natural[degree.number - 1]
        }
    }

    static func isMinorQuality(_ suffix: String) -> Bool {
        if suffix.hasPrefix("maj") { return false }
        return suffix.hasPrefix("m") || suffix.hasPrefix("min")
            || suffix.hasPrefix("dim") || suffix.hasPrefix("°")
    }

    static func strippingMinorMark(_ suffix: String) -> String {
        if suffix.hasPrefix("maj") { return suffix }
        if suffix.hasPrefix("min") { return String(suffix.dropFirst(3)) }
        if suffix.hasPrefix("m") { return String(suffix.dropFirst(1)) }
        return suffix
    }

    public static func extractLine(_ line: String) -> (text: String, chords: [(column: Int, symbol: String)]) {
        var text = ""
        var chords: [(column: Int, symbol: String)] = []
        var rest = Substring(line)
        while let open = rest.firstIndex(of: "[") {
            text += rest[..<open]
            let afterOpen = rest.index(after: open)
            guard let close = rest[afterOpen...].firstIndex(of: "]") else {
                text += rest[open...]
                rest = Substring("")
                break
            }
            // A bracket left open before the next one ("[1/3 [4]", a typo in
            // a chart): the chord up to the next bracket, then that one.
            if let reopen = rest[afterOpen..<close].firstIndex(of: "[") {
                let token = String(rest[afterOpen..<reopen])
                if isBracketChord(token) {
                    chords.append((column: text.count, symbol: token.trimmingCharacters(in: .whitespaces)))
                } else {
                    text += rest[open..<reopen]
                }
                rest = rest[reopen...]
                continue
            }
            let token = String(rest[afterOpen..<close])
            if isBracketChord(token) {
                chords.append((column: text.count, symbol: token.trimmingCharacters(in: .whitespaces)))
            } else {
                text += rest[open...close]
            }
            rest = rest[rest.index(after: close)...]
        }
        text += rest
        return (text, chords)
    }

    /// Words one space apart on each line, with none before the first or
    /// after the last; each chord stays on its letter, and one that was in
    /// a gap that closed goes onto the word after it.
    public static func tidiedSpaces(_ text: String, chords: [ChordPlacement]) -> (text: String, chords: [ChordPlacement]) {
        var lines = text.components(separatedBy: "\n")
        var chords = chords
        for l in lines.indices {
            let chars = Array(lines[l])
            var kept: [Character] = []
            var map = [Int](repeating: 0, count: chars.count + 1)
            for (index, c) in chars.enumerated() {
                map[index] = kept.count
                if c == " ", kept.isEmpty || kept.last == " " || chars[index...].allSatisfy({ $0 == " " }) { continue }
                kept.append(c)
            }
            map[chars.count] = kept.count
            guard kept.count != chars.count else { continue }
            lines[l] = String(kept)
            for c in chords.indices where chords[c].line == l {
                chords[c].column = map[min(max(0, chords[c].column), chars.count)]
            }
        }
        return (lines.joined(separator: "\n"), chords)
    }

    public static func extract(_ text: String) -> (text: String, chords: [ChordPlacement]) {
        var cleanLines: [String] = []
        var placements: [ChordPlacement] = []
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            let extracted = extractLine(line)
            cleanLines.append(extracted.text)
            placements.append(contentsOf: extracted.chords.map {
                ChordPlacement(line: index, column: $0.column, symbol: $0.symbol)
            })
        }
        return (cleanLines.joined(separator: "\n"), placements)
    }

    public static func bracketed(_ text: String, chords: [ChordPlacement]) -> String {
        var lines = text.isEmpty ? [""] : text.components(separatedBy: "\n")
        let byLine = Dictionary(grouping: chords, by: \.line)
        for (lineIndex, placements) in byLine {
            while lines.count <= lineIndex { lines.append("") }
            var line = lines[lineIndex]

            // From the end back, chords in one spot (after the last word, or
            // a part with no words) in the order they are played.
            for (_, placement) in placements.enumerated()
                .sorted(by: { ($0.element.column, $0.offset) > ($1.element.column, $1.offset) }) {
                let column = min(max(0, placement.column), line.count)
                let at = line.index(line.startIndex, offsetBy: column)
                line.insert(contentsOf: "[\(placement.symbol)]", at: at)
            }
            lines[lineIndex] = line
        }
        return lines.joined(separator: "\n")
    }

    static let naturalPitchClasses: [Character: Int] = [
        "C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11,
    ]

    static let symbolRegex = try! NSRegularExpression(
        pattern: "^([A-G][#b]?)((?:maj|min|ma|mi|dim|aug|sus|add|[mM0-9()#b+°ø*Δ-])*)(?:/([A-G][#b]?))?$"
    )
}
