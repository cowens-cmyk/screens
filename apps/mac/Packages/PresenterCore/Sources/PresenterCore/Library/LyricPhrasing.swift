import Foundation

/// Song slides that read as whole phrases. A chord chart breaks its lines
/// where the chords fit on the page, not where the words pause: "Can be
/// calmed and broken for" then "my regard", "I want to be close close to"
/// then "Your side". Shown as written, a slide can end mid-phrase and the
/// next one start with its tail. These rules put such lines back together
/// before the lines are paired into slides, and choose where a line too
/// long for the screen is cut.
public enum LyricPhrasing {

    /// Words a phrase never ends on: articles, possessives, conjunctions
    /// and "of". A line ending on one always takes the next.
    static let boundWords: Set<String> = [
        "the", "a", "an", "my", "your", "his", "her", "its", "our", "their", "thy", "thine", "whose", "every",
        "and", "or", "nor", "but", "than", "of",
    ]

    /// Prepositions, which can end a phrase ("the one I hold onto", "a
    /// reason to") or lead into the next line ("close to / Your side"). A
    /// line ending on one takes the next only when that starts lower-case
    /// or with what a preposition takes: "the", "Your", "Him".
    static let prepositions: Set<String> = [
        "to", "with", "from", "into", "unto", "onto", "upon", "for", "by", "at",
    ]

    /// Words a preposition's object starts with.
    static let objectStarts: Set<String> = [
        "the", "a", "an", "my", "your", "his", "her", "its", "our", "their", "thy", "thine", "every",
        "him", "me", "us", "them", "this", "these", "those", "you",
    ]

    /// Words that lead into what follows, where a long line is not cut.
    static var leadingWords: Set<String> { boundWords.union(prepositions) }

    /// Words that start a new phrase, where a long line is best cut.
    /// Words a line starts with when it is a clause of its own.
    static let subjects: Set<String> = [
        "i", "you", "we", "he", "she", "they", "it", "there", "this", "i'm", "you're", "we're", "it's",
        "there's", "let", "who", "what", "how", "why", "is", "are", "was", "were", "will", "can",
    ]

    static let phraseStarts: Set<String> = [
        "and", "but", "or", "so", "when", "where", "who", "that", "as", "till", "until", "oh", "o",
        "now", "then", "for", "because", "though", "while",
    ]

    /// Words a line starts with when it finishes the one before ("Before
    /// the Lamb / Of God and sing", "There is a King / That can…").
    static let leansBack: Set<String> = ["that", "who", "whose", "whom", "which", "of", "than"]

    /// Words a line ends on that lead into the next ("He said that / He's
    /// with me even though / I walk through the valley").
    static let leadsOn: Set<String> = ["that", "though", "when", "if", "because", "'cause", "where", "while", "till", "until"]

    /// A line of this many words or fewer is likely half a phrase.
    static let shortLine = 5

    /// A joined line never grows past this many letters: past it, the
    /// chart's own break stays.
    public static let longestJoin = 56

    /// `stanza` (chart lines, inline chords and all) with each fragment put
    /// back on the line it finishes: a line that starts lower-case; one
    /// after a line ending on a word that leads into the next ("the",
    /// "my", "and", "close to / Your side"). `capitalizes` says whether
    /// the chart starts its lines with a capital; a chart written all in
    /// lower case gives no such sign.
    public static func joined(_ stanza: [String], capitalizes: Bool = true) -> [String] {
        var out: [String] = []
        for line in stanza {
            let words = text(line)
            if let previous = out.last {
                let before = text(previous)
                let continues = continues(before, with: words, capitalizes: capitalizes)
                if continues, hasWords(before), hasWords(words),
                   before.count + 1 + words.count <= longestJoin {
                    out[out.count - 1] = previous.trimmingCharacters(in: .whitespaces)
                        + " " + lowered(line.trimmingCharacters(in: .whitespaces))
                    continue
                }
            }
            out.append(line)
        }
        return out
    }

    /// Whether the line `next` finishes the line `line`.
    static func continues(_ line: String, with next: String, capitalizes: Bool) -> Bool {
        if let end = line.last, ".!?;:".contains(end) { return false }
        guard let last = words(line).last?.lowercased(), let first = words(next).first?.lowercased() else { return false }
        if capitalizes && startsLowerCase(next) { return true }
        if boundWords.contains(last) { return true }
        // "Before the Lamb / Of God and sing", "Christ is born / In Bethlehem".
        let nextWords = words(next)
        let lineWords = words(line).map { $0.lowercased() }
        if first == "of" || (nextWords.count <= 2 && (prepositions.contains(first) || ["in", "on", "than", "through"].contains(first))) { return true }
        // "The one who conquered / Death and grave", "The King of Love had
        // given up / His life": a verb left without its object takes the
        // short line that gives it one.
        if nextWords.count <= 3, !phraseStarts.contains(first), !subjects.contains(first),
           (last.count > 5 && last.hasSuffix("ed") && !["up", "down", "out", "away", "off"].contains(first)
               && (objectStarts.contains(first) || !Set(lineWords).isDisjoint(with: ["who", "had", "has", "have"])))
            || (last == "up" && objectStarts.contains(first)) { return true }
        // "It's never been about / Performance perfection", "Does anybody
        // want to be / Worthy forgiven": an unfinished clause takes the
        // short line that finishes it.
        if nextWords.count <= 3, !phraseStarts.contains(first),
           last == "about" || (last == "be" && lineWords.dropLast().last == "to") { return true }
        // "close to / Your side", "only good at / Letting you down".
        if prepositions.contains(last) { return objectStarts.contains(first) || first.hasSuffix("ing") }
        return false
    }

    // MARK: Lines into slides

    /// `stanza`'s lines on slides of at most `perSlide` lines each, with
    /// the breaks between slides where the words pause. A line that
    /// finishes the one before (`continues`) is put on the line it
    /// finishes and never left for the next slide; the slides are paired
    /// around it as the chart runs where nothing is gained.
    public static func slides(_ stanza: [String], perSlide: Int, capitalizes: Bool = true) -> [[String]] {
        let most = max(1, perSlide)
        let texts = stanza.map(text)
        // links[i]: line i + 1 finishes line i.
        let links = stanza.indices.dropLast().map { i in
            hasWords(texts[i]) && hasWords(texts[i + 1]) && continues(texts[i], with: texts[i + 1], capitalizes: capitalizes)
        }
        /// The lines `range` shows, each finishing line put on the one it
        /// finishes. Nil when they don't fit on a slide.
        func shown(_ range: Range<Int>) -> [String]? {
            let lines = joined(Array(stanza[range]), capitalizes: capitalizes)
            return lines.count <= most ? lines : nil
        }
        // A chart in short lines writes a phrase in two ("How great the
        // chasm / That lay between us"): a run of short lines pairs from its
        // first, whatever came before it.
        // A two-word line after a long one is its tail ("It is the night
        // of our dear / Saviour's birth"), unless it is a phrase of its own
        // ("Praise Him", "Hallelujah hallelujah"): words that start other
        // lines too, or the same word twice.
        let starts = texts.compactMap { words($0).first?.lowercased() }
        let tail = stanza.indices.map { i -> Bool in
            guard i > 0, !(texts[i - 1].last.map { ".!?;:".contains($0) } ?? false) else { return false }
            let line = words(texts[i]).map { $0.lowercased() }, before = words(texts[i - 1]).map { $0.lowercased() }
            guard line.count == 2, before.count > shortLine, line[0] != line[1], !phraseStarts.contains(line[0]),
                  !before.contains(line[0]) else { return false }
            return starts.filter { $0 == line[0] }.count == 1
        }
        // A stanza that goes round again ("You are here / You're moving in
        // our midst / I worship You", then "You are here / You're working in
        // this place / I worship You"): each round starts a slide. A round
        // is the first line again, at least three lines on, with the second or
        // third line again after it; a short opener ("Hallelujah hallelujah")
        // counts only when its whole round comes again, and a round started by
        // a short call ("We say") is left to the pairing. Short lines pair up
        // afresh in each round.
        let said = texts.map { words($0).map { $0.lowercased() } }
        let restarts = stanza.indices.map { i -> Bool in
            guard i > 2, said[i] == said[0], said[i - 1] != said[0], said[i - 1].count > 2 else { return false }
            let whole = i + 2 < said.count && said[i + 1] == said[1] && said[i + 2] == said[2]
            guard said[0].count >= 3 || whole else { return false }
            return whole || (i + 1 < said.count && said[i + 1] == said[1]) || (i + 2 < said.count && said[i + 2] == said[2])
        }
        // A word sung twice ("Hallelujah hallelujah", "Jesus Jesus").
        let shouts = said.map { $0.count == 2 && $0[0] == $0[1] }
        var short = stanza.indices.map { hasWords(texts[$0]) && words(texts[$0]).count <= shortLine && !tail[$0] }
        // "In the humble town of David / A Savior born today / The one who
        // would / Be called Emmanuel…": a first line a word or two long, then
        // short lines to the end, an odd number of them, pairs from the first
        // line, so neither end is left alone.
        if stanza.count >= 4, !short[0], hasWords(texts[0]), words(texts[0]).count <= shortLine + 2,
           (stanza.count - 1) % 2 == 1, short.dropFirst().allSatisfy({ $0 }) {
            short[0] = true
        }
        var runStart = Array(stanza.indices)
        for i in stanza.indices.dropFirst() where short[i] && short[i - 1] && !restarts[i] { runStart[i] = runStart[i - 1] }
        // Where line i falls in the pairing. A chart line cut short ("It's
        // never been about / Performance perfection", "But nothing's more
        // real / Than this") is one sung line: the pairs count it once. Other
        // joins ("You're coming / Into focus") keep the chart's own count.
        var place = Array(repeating: 0, count: stanza.count)
        for i in stanza.indices.dropFirst() {
            place[i] = place[i - 1] + (links[i - 1] && cutShort(said[i - 1], said[i]) ? 0 : 1)
        }
        /// What a break between slides before line `i` costs.
        func breakCost(_ i: Int) -> Double {
            // Worse than a slide more: "Can be calmed and broken for", then
            // "my regard" on the next.
            if links[i - 1] { return 2.5 }
            var cost = 0.0
            if let last = words(texts[i - 1]).last?.lowercased(), boundWords.contains(last) || leadsOn.contains(last) { cost += 0.6 }
            // "Before the Lamb / Of God", "The King who was / Who is",
            // "Christ is born / In Bethlehem".
            let next = words(texts[i])
            if let first = next.first?.lowercased(),
               leansBack.contains(first)
                || (next.count <= 2 && prepositions.union(["in", "on"]).contains(first))
                || (next.count <= 4 && finishingPrepositions.contains(first)) { cost += 0.5 }
            if short[i], short[i - 1], (place[i] - place[runStart[i]]) % 2 == 1 { cost += 0.4 }
            if tail[i] { cost += 0.8 }
            return cost
        }
        guard !stanza.isEmpty else { return [] }
        // best[i]: the cheapest slides for stanza[..<i], and its last slide.
        // A slide costs 1, a break what breakCost says, a short slide a
        // little more (so the chart's own pairing stays where nothing is
        // gained), and one holding more lines than it shows more than a
        // slide: lines are put together only so a phrase isn't left for
        // the next slide, never just to save one.
        var best: [(cost: Double, last: [String], size: Int)] = Array(repeating: (.infinity, [], 0), count: stanza.count + 1)
        best[0].cost = 0
        for end in 1...stanza.count {
            for size in 1...end {
                let start = end - size
                guard best[start].cost < .infinity, let lines = shown(start..<end) else {
                    if size > most { break } else { continue }
                }
                // A round keeps the chart's pairing from its first line.
                // "Hallelujah hallelujah" is a phrase of its own, not the
                // first half of "I know it was the blood".
                let shout = (start..<(end - 1)).contains { shouts[$0] && said[$0 + 1].count >= 4 }
                let cost = best[start].cost + 1 + (start > 0 ? breakCost(start) + (restarts[start - 1] && !shouts[start - 1] ? 0.3 : 0) : 0)
                    + (size < most ? 0.05 : 0) + (size > most ? 0.9 : 0)
                    + (restarts[(start + 1)..<end].contains(true) ? 1.5 : 0) + (shout ? 0.2 : 0)
                if cost < best[end].cost - 1e-9 { best[end] = (cost, lines, size) }
            }
        }
        var out: [[String]] = []
        var end = stanza.count
        while end > 0 {
            out.insert(best[end].last, at: 0)
            end -= best[end].size
        }
        guard most >= 2 else { return out }
        return out.map { $0.count == 1 ? halves($0[0]) ?? $0 : $0 }
    }

    /// A line left alone on its slide, shown as two lines where it falls in
    /// two: its halves when it says the same thing twice ("Hallelujah /
    /// hallelujah"), else before an "and", "but", "or" or "so" with three
    /// words or more each side ("They looked up / and saw a star"). Chords
    /// stay on their words. Nil when it doesn't fall in two.
    static func halves(_ line: String) -> [String]? {
        let sung = words(text(line))
        let said = sung.map { $0.lowercased() }
        var at: Int?
        if said.count >= 2, said.count % 2 == 0, Array(said[..<(said.count / 2)]) == Array(said[(said.count / 2)...]) {
            at = said.count / 2
        } else {
            // "Let it rise / let praise arise": the line's first word sung
            // again starts its second half.
            // "No more pain / and no more sorrow": a joining word goes with it.
            let again = said.indices.filter { $0 >= 3 && said.count - $0 >= 3 && said[$0] == said[0] }.first
                .flatMap { $0 >= 4 && ["and", "but", "or", "so"].contains(said[$0 - 1]) ? $0 - 1 : $0 }
            at = (lowerable.contains(said[0]) || ["i", "he", "she", "his", "her", "it", "that"].contains(said[0]) ? nil : again)
                ?? said.indices.filter { $0 >= 3 && said.count - $0 >= 3 && ["and", "but", "or", "so"].contains(said[$0]) }
                .min { abs(2 * $0 - said.count) < abs(2 * $1 - said.count) }
        }
        guard let at else { return nil }
        // Chunks between spaces; a chunk of chords alone goes with the word
        // after it.
        let chunks = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        var count = 0, cutChunk: Int?
        for (index, chunk) in chunks.enumerated() {
            let inChunk = words(text(chunk)).count
            guard inChunk > 0 else { continue }
            if count == at { cutChunk = index; break }
            count += inChunk
            if count > at { return nil }
        }
        guard var cut = cutChunk else { return nil }
        while cut > 1, words(text(chunks[cut - 1])).isEmpty { cut -= 1 }
        let first = chunks[..<cut].joined(separator: " "), second = chunks[cut...].joined(separator: " ")
        guard hasWords(text(first)), hasWords(text(second)) else { return nil }
        return [first, second]
    }

    /// Whether `line` then `next` (lower-case words) is one sung line the
    /// chart cut short: a clause left open ("about", "to be") or a
    /// comparison finished ("than this").
    static func cutShort(_ line: [String], _ next: [String]) -> Bool {
        guard let last = line.last, let first = next.first else { return false }
        return first == "than" || last == "about" || (last == "be" && line.dropLast().last == "to")
    }

    /// Prepositions a short line starts with when it finishes the line
    /// before ("And lead me in Your love / To those around me", "Where Your
    /// blood was spilled / For my ransom"), where "With every step" or "In
    /// greater measure" starts a phrase of its own.
    static let finishingPrepositions: Set<String> = ["to", "unto", "upon", "for", "from"]

    /// Small words that start a joined-on line in lower case ("Glory to /
    /// The newborn King" reads "Glory to the newborn King"). Never "You",
    /// "His", "Thy": those are capitalised for God.
    static let lowerable: Set<String> = [
        "the", "a", "an", "and", "or", "but", "of", "to", "in", "on", "with", "for", "from", "at", "by",
        "my", "our", "their", "this", "these", "those", "every", "all", "me", "us", "them", "than", "through", "up",
    ]

    /// `line` with its first sung word in lower case when it is one of
    /// `lowerable`, chords left as they are.
    static func lowered(_ line: String) -> String {
        guard let first = words(text(line)).first, lowerable.contains(first.lowercased()),
              first.first?.isUppercase == true, first.dropFirst().allSatisfy({ !$0.isUppercase }) else { return line }
        var chars = Array(line)
        var inChord = false
        for i in chars.indices {
            if chars[i] == "[" { inChord = true } else if chars[i] == "]" { inChord = false } else if !inChord, chars[i].isLetter {
                chars[i] = Character(chars[i].lowercased())
                break
            }
        }
        return String(chars)
    }

    /// Whether a chart starts most of its sung lines with a capital.
    public static func capitalizes(_ lines: [String]) -> Bool {
        let firsts = lines.compactMap { firstLetter(text($0)) }
        guard firsts.count >= 3 else { return true }
        return Double(firsts.filter(\.isUppercase).count) / Double(firsts.count) >= 0.6
    }

    // MARK: Cutting a long line

    /// Where to cut `characters` (one line of words) in two: at a space,
    /// near the middle, but not after a word that leads into the next, and
    /// rather before a new phrase ("Yours is the kingdom | Yours is the
    /// glory", "Our God dwelt among us | and…"). Nil when there's no space
    /// between words.
    public static func cut(in characters: [Character]) -> Int? {
        rankedCuts(in: characters).first
    }

    /// Every space between words in `characters`, the best place to cut
    /// first.
    public static func rankedCuts(in characters: [Character]) -> [Int] {
        let spaces = characters.indices.filter { index in
            characters[index] == " "
                && characters[..<index].contains { $0 != " " }
                && characters[(index + 1)...].contains { $0 != " " }
        }
        let firstWord = words(String(characters)).first?.lowercased()
        let total = Double(max(1, characters.count))
        func score(_ index: Int) -> Double {
            let left = String(characters[..<index]).trimmingCharacters(in: .whitespaces)
            let right = String(characters[(index + 1)...]).trimmingCharacters(in: .whitespaces)
            let leftWords = words(left), rightWords = words(right)
            var score = 2 * abs(Double(left.count) - Double(right.count)) / total
            if let last = leftWords.last, leadingWords.contains(last.lowercased()) { score += 1.0 }
            if leftWords.count < 2 || rightWords.count < 2 { score += 0.6 }
            if let next = rightWords.first?.lowercased() {
                if phraseStarts.contains(next) { score -= 0.2 }
                if next == firstWord, rightWords.count > 1 { score -= 0.3 }
            }
            if let end = left.last, ",;:.!?".contains(end) { score -= 0.4 }
            return score
        }
        let scored = spaces.map { ($0, score($0)) }
        return scored.sorted { $0.1 != $1.1 ? $0.1 < $1.1 : abs($0.0 * 2 - characters.count) < abs($1.0 * 2 - characters.count) }
            .map(\.0)
    }

    // MARK: Words

    /// The sung words of a chart line, chords left out.
    static func text(_ line: String) -> String {
        ChordMath.extractLine(line).text.trimmingCharacters(in: .whitespaces)
    }

    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "\u{2019}") })
            .map(String.init)
    }

    static func hasWords(_ text: String) -> Bool { text.contains(where: \.isLetter) }

    static func firstLetter(_ text: String) -> Character? { text.first(where: \.isLetter) }

    static func startsLowerCase(_ text: String) -> Bool { firstLetter(text)?.isLowercase == true }

    static func endsLeading(_ text: String) -> Bool {
        guard let last = words(text).last else { return false }
        return leadingWords.contains(last.lowercased())
    }
}
