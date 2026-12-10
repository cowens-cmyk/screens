import CoreText
import Foundation
import PresenterCore
import RenderEngine

/// The stage's lyrics as one run of words, broken again where they fill the
/// box rather than where the audience slide breaks them.
///
/// An audience slide is cut for the room ("Oh how I love You / Jesus I love
/// You"), and on the stage each of its lines used to be a line of its own:
/// a short one left most of the width empty and a long one shrank the whole
/// slide. Chords keep a line from wrapping in the renderer, so the breaking
/// happens here: the words are joined, then cut into whichever number of
/// lines lets them be drawn largest in the box, balanced so the lines are
/// about as long as each other. Each chord moves with the letter it sits on.
/// When the slide's own lines are already drawn as large, they stay.
public enum LyricFlow {

    public struct Flowed: Equatable, Sendable {
        public var text: String
        public var chords: [ChordPlacement]
    }

    /// - Parameters:
    ///   - width, height: the box, in the stage's own units.
    ///   - fontSize, minFontSize: the box's largest and smallest sizes.
    ///   - maxLines: at most this many lines.
    public static func flowed(
        _ text: String, chords: [ChordPlacement],
        width: Double, height: Double, fontName: String?, fontSize: Double, minFontSize: Double?,
        maxLines: Int = 4
    ) -> Flowed {
        let original = Flowed(text: text, chords: chords)
        guard width > 0, height > 0, fontSize > 0 else { return original }
        let key = Key(text: text, chords: chords.map { "\($0.line):\($0.column):\($0.symbol)" },
                      width: width, height: height, fontName: fontName,
                      fontSize: fontSize, minFontSize: minFontSize, maxLines: maxLines)
        if let cached = cache.withLock({ $0[key] }) { return cached }
        let result = compute(original, key: key)
        cache.withLock { cache in
            if cache.count >= 256 { cache.removeAll(keepingCapacity: true) }
            cache[key] = result
        }
        return result
    }

    private struct Key: Hashable {
        var text: String
        var chords: [String]
        var width: Double
        var height: Double
        var fontName: String?
        var fontSize: Double
        var minFontSize: Double?
        var maxLines: Int
    }

    private static let cache = Locked<[Key: Flowed]>([:])

    private static func compute(_ original: Flowed, key: Key) -> Flowed {
        let lines = original.text.components(separatedBy: "\n").map { Array($0) }
        // The joined words, and where each original line starts in them.
        var joined: [Character] = []
        var starts: [Int] = []
        for (index, line) in lines.enumerated() {
            if index > 0, !joined.isEmpty, !line.isEmpty, joined.last != " " { joined.append(" ") }
            starts.append(joined.count)
            joined.append(contentsOf: line)
        }
        let trimmed = String(joined).trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return original }
        let positions = original.chords.compactMap { chord -> (Int, String)? in
            guard starts.indices.contains(chord.line) else { return nil }
            // A chord past its line's last letter ("already won [G]") stays
            // at that line's end: where the line ends in a space no space is
            // added between the lines, and its column was the next line's
            // first letter, so the chord went onto the next line.
            let end = starts[chord.line] + lines[chord.line].count
            let last = chord.line + 1 < starts.count ? min(end, starts[chord.line + 1] - 1) : end
            return (starts[chord.line] + min(max(0, chord.column), max(0, last - starts[chord.line])), chord.symbol)
        }

        let font = CTFontCreateWithName((key.fontName ?? "HelveticaNeue-Bold") as CFString, key.fontSize, nil)
        let offsets = prefixWidths(String(joined), font: font)
        let spaces = joined.indices.filter { joined[$0] == " " }
        // The spaces where the song's own lines meet: a break there keeps a
        // phrase together ("bright shining as the sun / We've no less days").
        let phraseEnds = Set(starts.dropFirst().map { $0 - 1 }.filter { joined.indices.contains($0) && joined[$0] == " " })

        // How far a line's chords reach, laid out as the renderer lays them
        // out (each at its letter, pushed right of the one before it): a
        // chord after the last word, or a few crowded at the end, reach past
        // the words, and fitting the words alone cut them off at the box's
        // edge ("6m" for 6m7).
        let chordFont = CTFontCreateCopyWithSymbolicTraits(
            CTFontCreateWithName((key.fontName ?? "HelveticaNeue-Bold") as CFString, key.fontSize * 0.9, nil),
            key.fontSize * 0.9, nil, .traitBold, .traitBold)
            ?? CTFontCreateWithName("HelveticaNeue-Bold" as CFString, key.fontSize * 0.9, nil)
        let chordGap = key.fontSize * 0.9 * 0.35
        // A line's height as the renderer stacks it: the words' row, and
        // over a line with chords a chord row at 0.9 of the size (measured,
        // not guessed: a guess too small let four chorded lines be chosen
        // where only three fit, and the last was cut off).
        func rowHeight(_ font: CTFont) -> Double {
            CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
        }
        let lineHeight = rowHeight(font) + (original.chords.isEmpty ? 0 : rowHeight(chordFont))
        func chordWidth(_ symbol: String) -> Double {
            let line = CTLineCreateWithAttributedString(
                NSAttributedString(string: symbol, attributes: [.init(kCTFontAttributeName as String): chordFont]))
            return CTLineGetTypographicBounds(line, nil, nil, nil)
        }
        let sortedPositions = positions.sorted { $0.0 < $1.0 }
        // The stage pads words under crowded chords (ChordStackPadding), so
        // a line's words reach further right by as much as they are moved.
        let spaceWidth = max(prefixWidths(" ", font: font).last ?? 1, 1)
        let hyphenWidth = prefixWidths("-", font: font).last ?? 0
        func reach(from: Int, through last: Int) -> Double {
            var cursor = -Double.greatestFiniteMagnitude
            var right = 0.0
            var shift = 0.0
            let end = min(last, joined.count)
            for (position, symbol) in sortedPositions where position >= from && position <= last {
                let at = min(position, joined.count)
                let natural = offsets[at] - offsets[from] + shift
                let push = cursor - natural
                if push > spaceWidth * ChordStackPadding.crowdTolerance, at > from, at < end, joined[at] != " " {
                    let insert = ChordStackPadding.crowdInsert(
                        push: push, inWord: joined[at - 1] != " ", space: spaceWidth, hyphen: hyphenWidth)
                    shift += Double(insert.filter { $0 == " " }.count) * spaceWidth
                        + (insert.hasPrefix("-") ? hyphenWidth : 0)
                }
                let x = max(offsets[at] - offsets[from] + shift, cursor)
                let width = chordWidth(symbol)
                right = max(right, x + width)
                cursor = x + width + chordGap
            }
            return max(right, offsets[end] - offsets[from] + shift)
        }

        var best: (scale: Double, breaks: [Int])?
        for count in 1 ... max(1, min(key.maxLines, spaces.count + 1)) {
            let breaks = balancedBreaks(count: count, spaces: spaces, phraseEnds: phraseEnds,
                                        offsets: offsets, length: joined.count)
            var widest = 0.0
            var from = 0
            for end in breaks + [joined.count] {
                widest = max(widest, offsets[end] - offsets[from], reach(from: from, through: end))
                from = min(end + 1, joined.count)
            }
            let scale = min(1, key.width / max(widest, 1), key.height / (Double(count) * lineHeight))
            // A line more only when it lets the words be drawn clearly larger.
            if best == nil || scale > best!.scale * 1.04 { best = (scale, breaks) }
            if scale >= 1 { break }
        }
        guard let breaks = best?.breaks, let bestScale = best?.scale else { return original }
        // The song's own lines, when they are already drawn as large: a
        // singer reads its phrasing more easily than a re-cut one.
        var widestOriginal = 0.0
        for (index, line) in lines.enumerated() {
            let start = starts[index]
            let through = index + 1 < starts.count ? starts[index + 1] - 1 : joined.count
            widestOriginal = max(widestOriginal, offsets[start + line.count] - offsets[start],
                                 reach(from: start, through: max(start, through)))
        }
        let originalScale = min(1, key.width / max(widestOriginal, 1),
                                key.height / (Double(lines.count) * lineHeight))
        // Re-cut only for words clearly larger: the phrasing is worth 10%.
        // But not when the song's lines would need the words smaller than
        // the box lets them go: the renderer would break them again itself,
        // into more lines than fit, and the last would be cut off.
        let minScale = key.minFontSize.map { $0 / key.fontSize } ?? 0
        let originalFits = originalScale >= minScale * 0.999 || bestScale <= originalScale
        if lines.count <= key.maxLines, originalScale >= bestScale * 0.9, originalFits { return original }

        // Cut the joined words at the breaks; a chord lands on its letter.
        var outLines: [String] = []
        var lineStarts: [Int] = []
        var from = 0
        for end in breaks + [joined.count] {
            lineStarts.append(from)
            outLines.append(String(joined[from ..< end]).trimmingCharacters(in: .whitespaces))
            from = min(end + 1, joined.count)
        }
        let placed = positions.map { position, symbol -> ChordPlacement in
            let line = max(0, (lineStarts.lastIndex { $0 <= position }) ?? 0)
            let leading = String(joined[lineStarts[line]...]).prefix { $0 == " " }.count
            return ChordPlacement(line: line, column: max(0, position - lineStarts[line] - leading), symbol: symbol)
        }
        return Flowed(text: outLines.joined(separator: "\n"), chords: placed)
    }

    /// The width of the text up to each character, and the whole at the end.
    private static func prefixWidths(_ text: String, font: CTFont) -> [Double] {
        let attributed = NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font])
        let line = CTLineCreateWithAttributedString(attributed)
        var widths: [Double] = []
        var utf16 = 0
        for character in text {
            widths.append(Double(CTLineGetOffsetForStringIndex(line, utf16, nil)))
            utf16 += character.utf16.count
        }
        widths.append(CTLineGetTypographicBounds(line, nil, nil, nil))
        return widths
    }

    /// Spaces to break at for `count` lines of about equal width. A space
    /// where two of the song's lines meet is taken over a nearer one when it
    /// is within a third of a line of the even break.
    private static func balancedBreaks(
        count: Int, spaces: [Int], phraseEnds: Set<Int> = [], offsets: [Double], length: Int
    ) -> [Int] {
        guard count > 1 else { return [] }
        let total = offsets[length]
        let bonus = total / Double(count) / 3
        var breaks: [Int] = []
        var after = -1
        for part in 1 ..< count {
            let target = total * Double(part) / Double(count)
            let choices = spaces.filter { $0 > after }
            func cost(_ space: Int) -> Double {
                abs(offsets[space] - target) - (phraseEnds.contains(space) ? bonus : 0)
            }
            guard let nearest = choices.min(by: { cost($0) < cost($1) }) else { break }
            breaks.append(nearest)
            after = nearest
        }
        return breaks
    }
}
