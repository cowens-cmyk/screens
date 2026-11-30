import Foundation
import XCTest
@testable import PresenterCore

/// Not a test: Sync All Songs from Shepherd worked out on a copy of the
/// library (SONGS_AUDIT_DIR/lib), nothing written. Checks each result is
/// what was asked: Shepherd's words, order and chords.
final class SongsSyncDryRun: XCTestCase {
    @LibraryActor
    func testDryRun() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["SONGS_AUDIT_DIR"], let keyPath = env["SHEPHERD_API_KEY_FILE"] else { throw XCTSkip("not requested") }
        let client = ShepherdClient(apiKey: try String(contentsOfFile: keyPath, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))
        let root = URL(fileURLWithPath: dir)
        var library: [Presentation] = []
        for file in try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("lib"), includingPropertiesForKeys: nil)
        where file.pathExtension == "automerge" {
            library.append(try TypedDocument<Presentation>(data: Data(contentsOf: file)).value)
        }
        var ids = Set<String>(), details: [ShepherdClient.SongDetail] = []
        for letter in "abcdefghijklmnopqrstuvwxyz0123456789".map(String.init) {
            for s in try await client.searchSongs(letter, limit: 500) where ids.insert(s.id).inserted {
                details.append(try await client.song(id: s.id))
            }
        }
        let linked = Set(library.compactMap(\.shepherdSongId))
        let (songs, copies) = ShepherdLibrarySync.distinct(details, linked: linked)
        var out = "shepherd \(details.count), distinct \(songs.count), copies \(copies.map { "\($0.copy.title) (\($0.copy.id.prefix(8)) copy of \($0.of.id.prefix(8)))" })\n"
        var taken = Set<String>(), tally: [String: Int] = [:], problems: [String] = []
        for song in songs.sorted(by: { $0.title < $1.title }) {
            let arrangement = ShepherdSongImport.trackedArrangement(of: song, id: nil)
            guard let chart = ShepherdSongImport.presentation(song: song, arrangement: arrangement) else {
                out += "SKIP \(song.title): no chart or lyrics\n"; tally["no chart", default: 0] += 1; continue
            }
            let existing = ShepherdLibrarySync.match(song, in: library, shepherdIDs: ids, taken: taken)
            if let existing { taken.insert(existing.id) }
            let tracked = existing.map { ShepherdSongImport.trackedArrangement(of: song, id: $0.shepherdArrangementId) } ?? arrangement
            let chart2 = existing == nil ? chart : (ShepherdSongImport.presentation(song: song, arrangement: tracked) ?? chart)
            let action = ShepherdLibrarySync.action(for: existing, chart: chart2)
            var result: Presentation = chart2
            switch action {
            case .create: tally["create", default: 0] += 1
            case .upToDate: tally["up to date", default: 0] += 1; result = existing!
            case .rebuild:
                tally["rebuild", default: 0] += 1
                result = ShepherdLibrarySync.rebuilt(existing!, with: chart2)
                out += "REBUILD \(song.title): order \(ShepherdLibrarySync.orderNames(existing!).count)→\(ShepherdLibrarySync.orderNames(result).count)\n"
            case .keepWords(let extra):
                tally["keep words", default: 0] += 1
                let kept = ShepherdLibrarySync.keepingWords(existing!, chart: chart2, chartHash: ShepherdSongImport.chartHash(song: song, arrangement: tracked), song: song, arrangement: tracked)
                result = kept.presentation
                out += "KEEP WORDS \(song.title): extra \(extra.prefix(12)), order sections missing \(kept.missingSections)\n"
            }
            // Checks: Shepherd's order, Shepherd's chords on its lines.
            if ShepherdLibrarySync.orderNames(result) != ShepherdLibrarySync.orderNames(chart2), action != .keepWords(onlyInScreens: []) {
                if case .keepWords = action {} else { problems.append("\(song.title): order \(ShepherdLibrarySync.orderNames(result)) vs \(ShepherdLibrarySync.orderNames(chart2))") }
            }
            let again = ShepherdChordMatch.matching(result, to: chart2)
            let selfCheck = ShepherdChordMatch.matching(chart2, to: chart2)
            if again.changedLines > selfCheck.changedLines || again.chordOnlySlides > selfCheck.chordOnlySlides {
                problems.append("\(song.title): \(again.changedLines) chord lines differ (chart against itself: \(selfCheck.changedLines)); \(again.examples.prefix(3))")
            }
            if ["How Great Thou Art (Live)", "I Speak Jesus"].contains(song.title), let existing {
                func secs(_ p: Presentation) -> String {
                    let names = Dictionary((p.sections ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
                    var seen: [String] = []
                    for sl in p.slides { let n = names[sl.sectionId ?? ""] ?? "?"; let first = sl.objects.first { $0.objectKind == .text }?.text.split(separator: "\n").first.map(String.init) ?? ""; seen.append("  [\(n)] \(first)") }
                    return seen.joined(separator: "\n")
                }
                out += "\n### \(song.title) SCREENS\n\(secs(existing))\n### SHEPHERD\n\(secs(chart2))\n"
            }
        }
        out += "\(tally)\nPROBLEMS \(problems.count)\n" + problems.joined(separator: "\n")
        try out.write(to: root.appendingPathComponent("dryrun.txt"), atomically: true, encoding: .utf8)
    }
}
