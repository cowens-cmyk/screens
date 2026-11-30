import AppKit
import Foundation
import PresenterCore

/// Sync All Songs from Shepherd…: every Shepherd song in the library, each
/// built from its chord chart (full words, Shepherd's order, the chart's
/// chords for the stage display), and every song in one "Songs" folder
/// (ShepherdLibrarySync). Says what it will do, asks, then does it. Run it
/// again any time; songs already matching are left alone.
@MainActor
enum SongLibrarySync {

    struct Rebuild {
        var id: String
        var name: String
        var before: Presentation
        var after: Presentation
    }

    struct Plan {
        var creates: [Presentation] = []
        var rebuilds: [Rebuild] = []
        /// Charts that leave a part out: chords matched, words kept.
        var keeps: [(rebuild: Rebuild, onlyInScreens: [String])] = []
        var upToDate = 0
        /// Library songs not in the Songs folder (any song, Shepherd's or not).
        var refile: [LibraryIndex.Entry] = []
        var noChart: [String] = []
        var copies: [String] = []
        var notOnShepherd: [String] = []
        var failed: [String] = []
    }

    static func survey(model: AppModel) async throws -> Plan {
        let sync = ShepherdSync.shared
        let client = sync.client
        await model.resident.ready([.theme])
        var plan = Plan()

        // The library's songs.
        var library: [Presentation] = []
        let entries = model.entries(of: .presentation)
        for start in stride(from: 0, to: entries.count, by: 40) {
            let batch = entries[start ..< min(start + 40, entries.count)].map(\.id)
            guard let loaded = try? await model.client.loadValues(Presentation.self, ids: batch) else { continue }
            library += batch.compactMap { loaded.values[$0] }.filter { $0.presentationKind == .song }
        }

        // Shepherd's songs, each once.
        let summaries = try await client.allSongs().filter { $0.archived != true }
        var details: [ShepherdClient.SongDetail] = []
        for summary in summaries {
            do { details.append(try await client.song(id: summary.id)) } catch { plan.failed.append(summary.title) }
        }
        let shepherdIDs = Set(summaries.map(\.id))
        let (songs, copies) = ShepherdLibrarySync.distinct(details, linked: Set(library.compactMap(\.shepherdSongId)))
        plan.copies = copies.map(\.copy.title)

        var taken = Set<String>()
        let live = sync.controls?.livePresentationID
        for song in songs.sorted(by: { $0.title.localizedStandardCompare($1.title) == .orderedAscending }) {
            let existing = ShepherdLibrarySync.match(song, in: library, shepherdIDs: shepherdIDs, taken: taken)
            if let existing { taken.insert(existing.id) }
            let arrangement = ShepherdSongImport.trackedArrangement(of: song, id: existing?.shepherdArrangementId)
            let options = sync.importOptions(playingKey: nil, model: model, themeId: existing?.themeId)
            guard let chart = ShepherdSongImport.presentation(song: song, arrangement: arrangement, options: options) else {
                plan.noChart.append(song.title)
                continue
            }
            guard let existing else {
                plan.creates.append(chart)
                continue
            }
            if existing.id == live { plan.failed.append("\(existing.name) (on screen now)"); continue }
            switch ShepherdLibrarySync.action(for: existing, chart: chart) {
            case .create: plan.creates.append(chart)
            case .upToDate: plan.upToDate += 1
            case .rebuild:
                plan.rebuilds.append(Rebuild(id: existing.id, name: existing.name, before: existing,
                                             after: ShepherdLibrarySync.rebuilt(existing, with: chart)))
            case .keepWords(let extra):
                let hash = ShepherdSongImport.chartHash(song: song, arrangement: arrangement)
                let kept = ShepherdLibrarySync.keepingWords(existing, chart: chart, chartHash: hash, song: song, arrangement: arrangement)
                plan.keeps.append((Rebuild(id: existing.id, name: existing.name, before: existing, after: kept.presentation), extra))
            }
        }
        plan.notOnShepherd = library.filter { !taken.contains($0.id) }.map(\.name)
        let songIDs = Set(library.map(\.id))
        plan.refile = entries.filter { songIDs.contains($0.id) && $0.subkind != ShepherdLibrarySync.folder }
        return plan
    }

    /// Writes the plan. A song changed since the survey is left alone.
    static func apply(_ plan: Plan, model: AppModel) async -> (created: Int, rebuilt: Int, kept: Int, filed: Int, skipped: [String]) {
        var created = 0, rebuilt = 0, kept = 0, skipped: [String] = []
        for song in plan.creates {
            do {
                _ = try await model.createInDrive(song, folder: ShepherdLibrarySync.folder).value
                created += 1
            } catch {
                skipped.append(song.name)
            }
        }
        func write(_ change: Rebuild) async -> Bool {
            let before = change.before, after = change.after
            let task = model.updatePresentation(change.id) { current in
                guard current.slides == before.slides, current.arrangements == before.arrangements else { return }
                var next = after
                next.folder = current.folder
                next.folderId = current.folderId
                current = next
            }
            guard (try? await task.value) != nil,
                  let written = try? await model.client.loadValue(Presentation.self, id: change.id),
                  written.slides == after.slides
            else { skipped.append(change.name); return false }
            ShepherdSync.shared.newerCharts[change.id] = nil
            return true
        }
        for change in plan.rebuilds where await write(change) { rebuilt += 1 }
        for keep in plan.keeps where await write(keep.rebuild) { kept += 1 }
        var filed = 0
        for entry in plan.refile {
            model.moveToFolder(entry, folder: ShepherdLibrarySync.folder)
            filed += 1
        }
        DiagnosticsStore.shared.note(
            "shepherd.allSongs",
            detail: "created \(created), rebuilt \(rebuilt), kept words \(kept), filed \(filed), skipped \(skipped)")
        return (created, rebuilt, kept, filed, skipped)
    }

    // MARK: The menu command

    private static var running = false

    static func runFromMenu(model: AppModel) async {
        guard !running else { return }
        guard ShepherdSync.shared.isConfigured else {
            tell("Shepherd isn't set up.", ShepherdError.notConfigured.errorDescription ?? "")
            return
        }
        running = true
        defer { running = false }
        let plan: Plan
        do {
            plan = try await survey(model: model)
        } catch {
            tell("Couldn't read Shepherd's songs.", error.localizedDescription)
            return
        }
        var lines: [String] = []
        if !plan.creates.isEmpty { lines.append("• Add \(plan.creates.count) songs from their Shepherd charts.") }
        if !plan.rebuilds.isEmpty {
            lines.append("• Rebuild \(plan.rebuilds.count) from Shepherd (words, order and chords): \(plan.rebuilds.map(\.name).joined(separator: ", ")).")
        }
        if !plan.keeps.isEmpty {
            lines.append("• Chords only for \(plan.keeps.map(\.rebuild.name).joined(separator: ", ")): Shepherd's chart leaves out words these songs sing, so their words and order stay. Complete those charts on Shepherd, then run this again.")
        }
        if !plan.refile.isEmpty { lines.append("• Move \(plan.refile.count) songs into the “\(ShepherdLibrarySync.folder)” folder.") }
        if plan.upToDate > 0 { lines.append("• \(plan.upToDate) already match Shepherd.") }
        var notes: [String] = []
        if !plan.noChart.isEmpty { notes.append("No chart or lyrics on Shepherd: \(plan.noChart.joined(separator: ", ")).") }
        if !plan.copies.isEmpty { notes.append("On Shepherd twice (imported once): \(plan.copies.joined(separator: ", ")).") }
        if !plan.notOnShepherd.isEmpty { notes.append("Not on Shepherd (kept, moved to Songs): \(plan.notOnShepherd.joined(separator: ", ")).") }
        if !plan.failed.isEmpty { notes.append("Skipped: \(plan.failed.joined(separator: ", ")).") }
        guard !plan.creates.isEmpty || !plan.rebuilds.isEmpty || !plan.keeps.isEmpty || !plan.refile.isEmpty else {
            tell("Every Shepherd song is in Screens and matches.", notes.joined(separator: "\n\n"))
            return
        }
        let message = (lines + (notes.isEmpty ? [] : [""] + notes)).joined(separator: "\n")
            + "\n\nNew songs use the lyrics import theme. Rebuilt songs keep their theme, backgrounds and other arrangements; chords set by hand give way to the chart's. This changes the library for every Mac, and Undo can't reverse it."
        guard QuitConfirmation.ask(title: "Sync all songs from Shepherd?", message: message, button: "Sync Songs") else { return }
        let done = await apply(plan, model: model)
        tell("Songs synced from Shepherd.",
             "Added \(done.created), rebuilt \(done.rebuilt), chords matched in \(done.kept), moved \(done.filed) into “\(ShepherdLibrarySync.folder)”."
             + (done.skipped.isEmpty ? "" : "\n\nLeft alone (changed meanwhile, or couldn't be written): \(done.skipped.joined(separator: ", ")). Run it again for those."))
    }

    private static func tell(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
