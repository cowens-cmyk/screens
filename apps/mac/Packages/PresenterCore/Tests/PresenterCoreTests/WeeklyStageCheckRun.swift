import Foundation
import XCTest
@testable import PresenterCore

/// Not a test: the weekly stage check (perf/tools/weekly-stage-check.sh).
/// For the songs in Shepherd's plans over the next days, checks against a
/// copy of the library what Match Chords to Shepherd would still change
/// (chords, chord-only parts, split words, extra spaces), lines the chart
/// lacks, songs not linked to Shepherd, and the key the stage shows against
/// the plan's key. Runs only with WEEKLY_CHECK_DIR (holding lib/*.automerge)
/// and SHEPHERD_API_KEY_FILE; writes report.txt there.
final class WeeklyStageCheckRun: XCTestCase {

    /// With WEEKLY_CHECK_FIX_DIR: for each song to fix, the song as Match
    /// Chords to Shepherd would write it, and the key the plan wants.
    struct Fix: Encodable {
        var id: String
        var name: String
        var displayKey: String?
        var before: Presentation?
        var after: Presentation?
    }

    @LibraryActor
    func testWeeklyCheck() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["WEEKLY_CHECK_DIR"], let keyPath = env["SHEPHERD_API_KEY_FILE"] else {
            throw XCTSkip("not requested")
        }
        let days = Int(env["WEEKLY_CHECK_DAYS"] ?? "") ?? 8
        let key = try String(contentsOfFile: keyPath, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let client = ShepherdClient(apiKey: key)
        let root = URL(fileURLWithPath: dir)

        // The library's songs, by Shepherd song id and by title.
        var songs: [Presentation] = []
        for file in try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("lib"), includingPropertiesForKeys: nil)
        where file.pathExtension == "automerge" {
            let p = try TypedDocument<Presentation>(data: Data(contentsOf: file)).value
            if p.presentationKind == .song { songs.append(p) }
        }
        func librarySong(_ planSong: ShepherdClient.PlanSong?, title: String) -> Presentation? {
            if let id = planSong?.id, let linked = songs.first(where: { $0.shepherdSongId == id }) { return linked }
            let wanted = ShepherdChordMatch.normalized(planSong?.title ?? title)
            return songs.first { ShepherdChordMatch.normalized($0.name) == wanted }
        }

        let format = DateFormatter()
        format.dateFormat = "yyyy-MM-dd"
        let today = Date()
        let until = Calendar.current.date(byAdding: .day, value: days, to: today)!
        let plans = try await client.plans(from: format.string(from: today), to: format.string(from: until))
            .sorted { ($0.startsAt ?? .distantFuture) < ($1.startsAt ?? .distantFuture) }

        var report = ""
        var problems = 0
        var checked = Set<String>()
        let day = DateFormatter()
        day.dateFormat = "EEE MMM d"
        for summary in plans {
            let plan = try await client.plan(id: summary.id)
            let items = plan.items.filter { $0.song != nil || $0.kind == "song" }
            guard !items.isEmpty else { continue }
            report += "\n\(summary.startsAt.map(day.string(from:)) ?? "?") — \(plan.title ?? plan.serviceType.name)\n"
            for item in items {
                let title = item.song?.title ?? item.title
                guard let song = librarySong(item.song, title: title) else {
                    report += "  ✗ \(title): not in the Screens library\n"
                    problems += 1
                    continue
                }
                var notes: [String] = []
                var fix = Fix(id: song.id, name: song.name)
                // The key the stage shows against the plan's.
                if let playing = item.song?.key, !playing.isEmpty, let musicKey = song.musicKey {
                    let shown = song.displayKey ?? musicKey
                    let wanted = ChordMath.displayKey(playing: playing, musicKey: musicKey) ?? playing
                    if ChordMath.parseKey(shown)?.pitchClass != ChordMath.parseKey(wanted)?.pitchClass {
                        notes.append("stage shows key \(shown), plan says \(playing) (Screens sets it when the plan syncs; check the plan synced)")
                        fix.displayKey = wanted
                    }
                }
                if checked.insert(song.id).inserted {
                    if let id = song.shepherdSongId, let detail = try? await client.song(id: id) {
                        let arrangement = ShepherdSongImport.trackedArrangement(of: detail, id: song.shepherdArrangementId)
                        if let chart = ShepherdSongImport.presentation(song: detail, arrangement: arrangement) {
                            let match = ShepherdChordMatch.matching(song, to: chart)
                            if match.changed {
                                // As Match Chords to Shepherd writes it (ShepherdChordSync.survey).
                                var after = match.presentation
                                after.shepherdChartHash = ShepherdSongImport.chartHash(song: detail, arrangement: arrangement)
                                if song.shepherdImportHash != nil,
                                   song.shepherdImportHash == ShepherdSongImport.fingerprint(song) {
                                    after.shepherdImportHash = ShepherdSongImport.fingerprint(after)
                                }
                                fix.after = after
                                fix.before = song
                            }
                            var would: [String] = []
                            if match.changedLines > 0 { would.append("\(match.changedLines) chord lines") }
                            if match.chordOnlySlides > 0 { would.append("\(match.chordOnlySlides) chord-only slides") }
                            if !match.joinedWords.isEmpty { would.append("split words \(Set(match.joinedWords).sorted())") }
                            if match.spacedLines > 0 { would.append("extra spaces on \(match.spacedLines) lines") }
                            if !would.isEmpty {
                                notes.append("Match Chords to Shepherd would fix: " + would.joined(separator: ", "))
                                for example in match.examples.prefix(4) { notes.append("    \(example)") }
                            }
                            if !match.unmatchedWords.isEmpty {
                                notes.append("lines the chart doesn't have (left as they are): \(match.unmatchedWords.count)")
                            }
                        } else {
                            notes.append("Shepherd has no chart or lyrics for it")
                        }
                    } else if song.shepherdSongId == nil {
                        notes.append("not linked to a Shepherd song")
                    } else {
                        notes.append("couldn't read it from Shepherd")
                    }
                }
                // Set but empty (the weekly script passes it through) means not asked.
                if let fixDir = env["WEEKLY_CHECK_FIX_DIR"], !fixDir.isEmpty, fix.after != nil || fix.displayKey != nil {
                    let file = URL(fileURLWithPath: fixDir).appendingPathComponent(song.id + ".json")
                    try JSONEncoder().encode(fix).write(to: file)
                }
                let real = notes.filter { !$0.hasPrefix("lines the chart") && !$0.hasPrefix("    ") }
                problems += real.count
                report += "  \(real.isEmpty ? "✓" : "✗") \(song.name)\(notes.isEmpty ? "" : ":")\n"
                for note in notes { report += "      \(note)\n" }
            }
        }
        if plans.isEmpty { report += "\nNo Shepherd plans in the next \(days) days.\n" }
        report = "Stage check \(format.string(from: today)): \(problems == 0 ? "all clear" : "\(problems) to look at")\n" + report
        try report.write(to: root.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
    }

    /// With WEEKLY_CHECK_ALL: every Shepherd song in the library, what
    /// Screens' own chord matching (ShepherdChordMatch.following) would
    /// change, and that doing it again changes nothing. Writes follow.txt.
    @LibraryActor
    func testEverySongFollowsItsChart() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["WEEKLY_CHECK_ALL"] != nil, let dir = env["WEEKLY_CHECK_DIR"],
              let keyPath = env["SHEPHERD_API_KEY_FILE"] else { throw XCTSkip("not requested") }
        let key = try String(contentsOfFile: keyPath, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let client = ShepherdClient(apiKey: key)
        let root = URL(fileURLWithPath: dir)
        var right = 0, other: [String] = [], report = "", itself = "", unedited = "", keys = ""
        for file in try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("lib"), includingPropertiesForKeys: nil)
            .sorted(by: { $0.path < $1.path }) where file.pathExtension == "automerge" {
            let song = try TypedDocument<Presentation>(data: Data(contentsOf: file)).value
            guard song.presentationKind == .song else { continue }
            guard let id = song.shepherdSongId, let detail = try? await client.song(id: id),
                  let chart = ShepherdSongImport.presentation(
                    song: detail, arrangement: ShepherdSongImport.trackedArrangement(of: detail, id: song.shepherdArrangementId))
            else {
                other.append(song.name)
                continue
            }
            func rows(_ p: Presentation) -> [String] {
                let names = Dictionary((p.sections ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
                return p.slides.flatMap { slide in
                    slide.objects.filter { $0.objectKind == .text }.map {
                        (slide.sectionId.flatMap { names[$0] } ?? "") + " | "
                            + ChordMath.bracketed($0.text, chords: $0.chords ?? []).replacingOccurrences(of: "\n", with: " / ")
                    }
                }
            }
            // The chart against itself changes nothing.
            if let odd = ShepherdChordMatch.following(chart, chart: chart) {
                itself += "\n\(song.name)\n"
                for (a, b) in zip(rows(chart), rows(odd)) where a != b { itself += "   chart \(a)\n   made  \(b)\n" }
            }
            let start = ContinuousClock.now
            if song.musicKey != chart.musicKey { keys += "\n   \(song.name): \(song.musicKey ?? "none"), chart \(chart.musicKey ?? "none")" }
            // As if someone had edited it today: nothing right may change.
            var touched = song
            touched.shepherdImportHash = nil
            if song.shepherdImportHash == ShepherdSongImport.fingerprint(song),
               let odd = ShepherdChordMatch.following(touched, chart: chart) {
                unedited += "\n\(song.name)\n"
                let parts = Set(zip(rows(song), rows(odd)).filter { $0.0 != $0.1 }.map { String($0.0.prefix { $0 != "|" }) })
                for row in rows(chart) where parts.contains(String(row.prefix { $0 != "|" })) { unedited += "      chart \(row)\n" }
                for (a, b) in zip(rows(song), rows(odd)) where a != b { unedited += "   was \(a)\n   now \(b)\n" }
            }
            guard let next = ShepherdChordMatch.following(song, chart: chart) else {
                right += 1
                continue
            }
            let took = start.duration(to: .now)
            let edits = song.chordEdits?.count ?? 0
            report += "\n\(song.name) (\(took), hand-set \(edits), \(song.shepherdImportHash == ShepherdSongImport.fingerprint(song) ? "as imported" : "edited"))\n"
            for (a, b) in zip(rows(song), rows(next)) where a != b { report += "   was \(a)\n   now \(b)\n" }
            // For perf/tools/chord-check.py, which reads the chart on its own.
            let after = root.appendingPathComponent("after")
            try FileManager.default.createDirectory(at: after, withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: after.appendingPathComponent(next.id + ".json"))
            XCTAssertNil(ShepherdChordMatch.following(next, chart: chart), "\(song.name) would be written again")
        }
        report = "right \(right), no chart \(other.count): \(other.joined(separator: ", "))\n" + report
        try (itself + "\n\nAS IMPORTED, IF EDITED" + unedited + "\n\nKEYS" + keys).write(to: root.appendingPathComponent("itself.txt"), atomically: true, encoding: .utf8)
        try report.write(to: root.appendingPathComponent("follow.txt"), atomically: true, encoding: .utf8)
    }
}
