import Foundation

/// Chords on a line with no words: an Intro, Interlude, Vamp or Turnaround
/// slide. They're played in order and shown in a row on the stage display,
/// so they're typed as a list ("1 4 6m 5") rather than placed over letters.
/// Stored as the chart import stores them: every chord at column 0 of its
/// line, in playing order.
public enum ChordOnlyLine {

    /// A line counts as wordless when it has no letters or numbers.
    public static func isWordless(_ text: String) -> Bool {
        !text.contains { $0.isLetter || $0.isNumber }
    }

    /// The chords as typed: anything between spaces, bar lines and commas.
    public static func symbols(from text: String) -> [String] {
        text.split { $0.isWhitespace || $0 == "|" || $0 == "," }.map(String.init)
    }

    /// The line's chords as they'd be typed.
    public static func text(of chords: [ChordPlacement]) -> String {
        chords.map(\.symbol).joined(separator: " ")
    }

    /// `slide` with `symbols` as line `line`'s chords, in order. A slide
    /// with no text gets an empty Lyrics box to hold them (the audience
    /// sees nothing on it; the stage shows the chords).
    public static func setting(_ symbols: [String], line: Int, in slide: Slide, newID: () -> String = { UUID().uuidString }) -> Slide {
        var out = slide
        let index: Int
        if let lyric = ChordEdits.lyricObject(of: slide), let found = slide.objects.firstIndex(where: { $0.id == lyric.id }) {
            index = found
        } else {
            guard !symbols.isEmpty else { return slide }
            out.objects.insert(SlideObject(id: newID(), objectKind: .text, name: "Lyrics", text: ""), at: 0)
            index = 0
        }
        var object = out.objects[index]
        var lines = object.text.components(separatedBy: "\n")
        while lines.count <= line { lines.append("") }
        object.text = lines.joined(separator: "\n")
        let all = object.chords ?? []
        let mine = symbols.map { ChordPlacement(line: line, column: 0, symbol: $0) }
        let chords = all.filter { $0.line < line } + mine + all.filter { $0.line > line }
        object.chords = chords.isEmpty ? nil : chords
        out.objects[index] = object
        return out
    }
}
