import Foundation
import XCTest
@testable import PresenterCore
@testable import SlideScene

/// Not a test: rebuilds every song in a snapshot of the library from the
/// Shepherd chart it keeps (chordProSource), the way an import or Update
/// from Shepherd builds it now, measured in the song's own theme. Runs only
/// with PHRASING_DIR set (holding lib/*.automerge and themes/*.automerge);
/// writes after/<song>.txt (the slides, one per line, " / " between lines)
/// and songs.tsv (each song: whether it is as imported, slides before and
/// after).
@MainActor
final class LyricPhrasingRun: XCTestCase {

    @LibraryActor
    static func load<E: DocumentEntity>(_ type: E.Type, _ url: URL) throws -> E {
        try TypedDocument<E>(data: Data(contentsOf: url)).value
    }

    static func words(_ slide: Slide) -> String {
        slide.objects.filter { $0.objectKind == .text && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map(\.text).joined(separator: "\n")
            .components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .joined(separator: " / ")
    }

    static func listing(_ p: Presentation) -> String {
        let names = Dictionary((p.sections ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        var out = "# \(p.name)  [\(p.id)]\n"
        var last: String?
        for (n, slide) in p.slides.enumerated() {
            let section = slide.sectionId.flatMap { names[$0] } ?? ""
            if section != last { out += "\n[\(section)]\n"; last = section }
            let text = words(slide)
            out += String(format: "%3d. ", n + 1) + (text.isEmpty ? "(blank)" : text) + "\n"
        }
        return out
    }

    func testRebuild() async throws {
        guard let dir = ProcessInfo.processInfo.environment["PHRASING_DIR"] else { throw XCTSkip("not requested") }
        let root = URL(fileURLWithPath: dir)
        let fm = FileManager.default
        var themes: [String: Theme] = [:]
        for file in try fm.contentsOfDirectory(at: root.appendingPathComponent("themes"), includingPropertiesForKeys: nil)
        where file.pathExtension == "automerge" {
            let theme = try await Self.load(Theme.self, file)
            themes[theme.id] = theme
        }
        let after = root.appendingPathComponent("after")
        let before = root.appendingPathComponent("before")
        try? fm.removeItem(at: after)
        try? fm.removeItem(at: before)
        let charts = root.appendingPathComponent("charts")
        try? fm.removeItem(at: charts)
        try fm.createDirectory(at: charts, withIntermediateDirectories: true)
        try fm.createDirectory(at: after, withIntermediateDirectories: true)
        try fm.createDirectory(at: before, withIntermediateDirectories: true)
        var table = "song\tid\tasImported\tslidesBefore\tslidesAfter\tsalted\n"
        for file in try fm.contentsOfDirectory(at: root.appendingPathComponent("lib"), includingPropertiesForKeys: nil)
        where file.pathExtension == "automerge" {
            let p = try await Self.load(Presentation.self, file)
            guard p.presentationKind == .song, let source = p.chordProSource else { continue }
            let theme = themes[p.themeId]
            let measure = LyricSlideFitter.lineCount(theme: { _ in theme })
            let counter: LyricSlideFit.LineCount = { slide, box, text in
                theme == nil ? nil : measure(slide, box, text)
            }
            let song = ShepherdClient.SongDetail(
                id: p.shepherdSongId ?? p.id, title: p.name, chordChart: source)
            guard let fresh = ShepherdSongImport.presentation(
                song: song, arrangement: nil, options: .init(themeId: p.themeId, lineCount: counter))
            else { continue }
            let rebuilt = ShepherdSongImport.replacing(p, with: fresh)
            let safe = p.name.filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" }
            try Self.listing(rebuilt).write(to: after.appendingPathComponent(safe + ".txt"), atomically: true, encoding: .utf8)
            try source.write(to: charts.appendingPathComponent(safe + ".txt"), atomically: true, encoding: .utf8)
            try Self.listing(p).write(to: before.appendingPathComponent(safe + ".txt"), atomically: true, encoding: .utf8)
            let asImported = p.shepherdImportHash != nil && p.shepherdImportHash == ShepherdSongImport.fingerprint(p)
            let salted = ShepherdSongImport.chartHash(song: song, arrangement: nil)
                != ShepherdSongImport.chartHash(song: ShepherdClient.SongDetail(
                    id: song.id, title: song.title, chordChart: "{comment: Verse}\nA"), arrangement: nil)
            table += "\(p.name)\t\(p.id)\t\(asImported)\t\(p.slides.count)\t\(rebuilt.slides.count)\t\(salted)\n"
        }
        try table.write(to: root.appendingPathComponent("songs.tsv"), atomically: true, encoding: .utf8)
    }
}
