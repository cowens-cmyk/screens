import Foundation
import XCTest
@testable import PresenterCore

/// Not a test: every Shepherd song against a copy of the Screens library
/// (read-only). Runs only with SONGS_AUDIT_DIR (lib/*.automerge) and
/// SHEPHERD_API_KEY_FILE; writes audit.tsv and summary.txt there.
final class SongsAuditRun: XCTestCase {

    @LibraryActor
    func testSongsAudit() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["SONGS_AUDIT_DIR"], let keyPath = env["SHEPHERD_API_KEY_FILE"] else { throw XCTSkip("not requested") }
        let key = try String(contentsOfFile: keyPath, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let client = ShepherdClient(apiKey: key)
        let root = URL(fileURLWithPath: dir)

        var library: [Presentation] = []
        for file in try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("lib"), includingPropertiesForKeys: nil)
        where file.pathExtension == "automerge" {
            library.append(try TypedDocument<Presentation>(data: Data(contentsOf: file)).value)
        }
        let songs = library.filter { $0.presentationKind == .song }

        // Every Shepherd song (the list pages through all of them).
        var summaries: [ShepherdClient.SongSummary] = []
        var seen = Set<String>()
        for letter in "abcdefghijklmnopqrstuvwxyz0123456789".map(String.init) {
            for s in try await client.searchSongs(letter, limit: 500) where seen.insert(s.id).inserted { summaries.append(s) }
        }

        func words(_ p: Presentation, order: Arrangement?) -> [String] {
            let byID = Dictionary(p.slides.map { ($0.sectionId ?? "", $0) }, uniquingKeysWith: { a, _ in a })
            _ = byID
            var slides = p.slides
            if let order {
                let bySection = Dictionary(grouping: p.slides, by: { $0.sectionId ?? "" })
                slides = order.sectionIds.flatMap { bySection[$0] ?? [] }
            }
            return slides.flatMap { $0.objects.filter { $0.objectKind == .text }.map(\.text) }
                .joined(separator: " ").lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        }
        func sectionNames(_ p: Presentation, _ order: Arrangement?) -> [String] {
            let names = Dictionary((p.sections ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
            return (order?.sectionIds ?? []).map { names[$0] ?? "?" }
        }
        func defaultOrder(_ p: Presentation) -> Arrangement? {
            p.arrangements?.first { $0.id == p.defaultArrangementId } ?? p.arrangements?.first
        }

        var rows = ["shepherd_id\ttitle\tstatus\tscreens_name\tfolder\tlinked\tchart\tedited\tchord_lines\tchord_only\tsequence\twords"]
        var counts: [String: Int] = [:]
        var detailNotes = ""
        var matched = Set<String>()
        for summary in summaries.sorted(by: { $0.title < $1.title }) {
            let detail = try await client.song(id: summary.id)
            let arrangement = ShepherdSongImport.trackedArrangement(of: detail, id: nil)
            let fresh = ShepherdSongImport.presentation(song: detail, arrangement: arrangement)
            let wanted = ShepherdChordMatch.normalized(detail.title)
            let song = songs.first { $0.shepherdSongId == detail.id }
                ?? songs.first { ShepherdChordMatch.normalized($0.name) == wanted }
            guard let song else {
                rows.append("\(detail.id)\t\(detail.title)\tmissing\t\t\t\t\(fresh == nil ? "no chart" : "")\t\t\t\t\t")
                counts["missing", default: 0] += 1
                continue
            }
            matched.insert(song.id)
            let linked = song.shepherdSongId == detail.id ? "yes" : (song.shepherdSongId == nil ? "no" : "other")
            let tracked = ShepherdSongImport.trackedArrangement(of: detail, id: song.shepherdArrangementId)
            let hash = ShepherdSongImport.chartHash(song: detail, arrangement: tracked)
            let decision = ShepherdSongImport.decision(for: song, chartHash: hash)
            let chart = decision == .upToDate ? "current" : "changed"
            let edited = (song.shepherdImportHash.map { $0 == ShepherdSongImport.fingerprint(song) } ?? false) ? "no" : "yes"
            var chordLines = "", chordOnly = "", sequence = "", wordsNote = ""
            if let fresh = ShepherdSongImport.presentation(song: detail, arrangement: tracked) {
                let match = ShepherdChordMatch.matching(song, to: fresh)
                chordLines = String(match.changedLines)
                chordOnly = String(match.chordOnlySlides)
                let a = sectionNames(song, defaultOrder(song)), b = sectionNames(fresh, defaultOrder(fresh))
                sequence = a == b ? "same" : "differs (screens \(a.count), shepherd \(b.count))"
                let wa = words(song, order: nil), wb = words(fresh, order: nil)
                let setA = Set(wa), setB = Set(wb)
                let missing = setB.subtracting(setA).count, extra = setA.subtracting(setB).count
                wordsNote = (missing == 0 && extra == 0) ? "same" : "\(missing) words missing, \(extra) extra"
                if missing + extra > 0 {
                    detailNotes += "\n== \(detail.title): missing in Screens \(setB.subtracting(setA).sorted()) | only in Screens \(setA.subtracting(setB).sorted())"
                }
            }
            var status = "ok"
            if chart != "current" || chordLines != "0" || sequence != "same" || wordsNote != "same" || chordOnly != "0" { status = "differs" }
            counts[status, default: 0] += 1
            rows.append("\(detail.id)\t\(detail.title)\t\(status)\t\(song.name)\t\(song.folder ?? "")\t\(linked)\t\(chart)\t\(edited)\t\(chordLines)\t\(chordOnly)\t\(sequence)\t\(wordsNote)")
        }
        let unmatched = songs.filter { !matched.contains($0.id) }
        for s in unmatched { rows.append("\t\tnot in shepherd\t\(s.name)\t\(s.folder ?? "")\t\(s.shepherdSongId == nil ? "no" : "yes")\t\t\t\t\t\t") }
        try rows.joined(separator: "\n").write(to: root.appendingPathComponent("audit.tsv"), atomically: true, encoding: .utf8)
        let summary = "shepherd songs \(summaries.count); library songs \(songs.count); presentations \(library.count)\n" +
            counts.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n") +
            "\nlibrary songs not matched to Shepherd: \(unmatched.count) \(unmatched.map(\.name))\n" +
            "folders: \(Dictionary(grouping: songs, by: { $0.folder ?? "(none)" }).mapValues(\.count))\n"
        try (summary + detailNotes).write(to: root.appendingPathComponent("summary.txt"), atomically: true, encoding: .utf8)
    }
}
