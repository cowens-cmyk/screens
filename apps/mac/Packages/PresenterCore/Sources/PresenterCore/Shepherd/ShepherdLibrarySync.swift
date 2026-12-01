import Foundation

/// Sync All Songs from Shepherd…: every Shepherd song in the library, built
/// from its chord chart (words, Shepherd's order, chords), in one "Songs"
/// folder. What each song needs is worked out here; the app writes it.
public enum ShepherdLibrarySync {

    /// The one folder every song lives in.
    public static let folder = "Songs"

    /// A song in Screens with this many words its Shepherd chart doesn't
    /// have (a verse the chart leaves out) keeps its words: only its chords
    /// and order follow Shepherd, and the chart is reported.
    public static let keptWordsThreshold = 4

    public enum Action: Equatable, Sendable {
        /// Not in Screens: a new song from the chart.
        case create
        /// In Screens: rebuilt from the chart (it keeps its id, theme,
        /// folder, backgrounds and other arrangements).
        case rebuild
        /// In Screens with words the chart lacks: chords and order from the
        /// chart, words kept.
        case keepWords(onlyInScreens: [String])
        /// Already exactly as the chart builds it.
        case upToDate
    }

    /// Shepherd's songs once each. Two songs with the same CCLI number and
    /// title are one song entered twice; the one the library already follows
    /// is kept, else the one with a chart, else the newest.
    public static func distinct(
        _ songs: [ShepherdClient.SongDetail], linked: Set<String>
    ) -> (songs: [ShepherdClient.SongDetail], copies: [(copy: ShepherdClient.SongDetail, of: ShepherdClient.SongDetail)]) {
        func key(_ song: ShepherdClient.SongDetail) -> String? {
            guard let ccli = song.ccliNumber?.trimmingCharacters(in: .whitespaces), !ccli.isEmpty else { return nil }
            return ccli + "|" + ShepherdChordMatch.normalized(song.title)
        }
        func rank(_ song: ShepherdClient.SongDetail) -> (Int, Int, Date) {
            (linked.contains(song.id) ? 1 : 0,
             ShepherdSongImport.hasText(song: song, arrangement: ShepherdSongImport.trackedArrangement(of: song, id: nil)) ? 1 : 0,
             song.updatedAt)
        }
        var kept: [String: ShepherdClient.SongDetail] = [:]
        var order: [String] = []
        var copies: [(ShepherdClient.SongDetail, ShepherdClient.SongDetail)] = []
        for song in songs {
            let k = key(song) ?? "id:" + song.id
            if let other = kept[k] {
                if rank(song) > rank(other) {
                    kept[k] = song
                    copies.append((other, song))
                } else {
                    copies.append((song, other))
                }
            } else {
                kept[k] = song
                order.append(k)
            }
        }
        return (order.compactMap { kept[$0] }, copies.map { (copy: $0.0, of: $0.1) })
    }

    /// The library song a Shepherd song is: the one linked to it, else one
    /// of the same title not linked to another song still on Shepherd.
    public static func match(
        _ song: ShepherdClient.SongDetail, in library: [Presentation], shepherdIDs: Set<String>, taken: Set<String>
    ) -> Presentation? {
        let songs = library.filter { $0.presentationKind == .song && !taken.contains($0.id) }
        if let linked = songs.first(where: { $0.shepherdSongId == song.id }) { return linked }
        let title = ShepherdChordMatch.normalized(song.title)
        return songs.first {
            ShepherdChordMatch.normalized($0.name) == title
                && ($0.shepherdSongId == nil || !shepherdIDs.contains($0.shepherdSongId!))
        }
    }

    /// Words a song shows that its chart doesn't have.
    public static func wordsOnlyIn(_ song: Presentation, notIn chart: Presentation) -> [String] {
        func words(_ p: Presentation) -> Set<String> {
            Set(p.slides.flatMap { $0.objects.filter { $0.objectKind == .text }.map(\.text) }
                .joined(separator: " ").lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty })
        }
        return words(song).subtracting(words(chart)).sorted()
    }

    public static func action(for existing: Presentation?, chart: Presentation) -> Action {
        guard let existing else { return .create }
        // Words only an earlier Shepherd chart had (a song still exactly as
        // it was imported) follow the chart; only words typed in Screens
        // are kept.
        let asImported = existing.shepherdImportHash.map { $0 == ShepherdSongImport.fingerprint(existing) } ?? false
        let extra = wordsOnlyIn(existing, notIn: chart)
        if !asImported, extra.count >= keptWordsThreshold { return .keepWords(onlyInScreens: extra) }
        if rebuilt(existing, with: chart).slides == existing.slides,
           existing.defaultArrangementId == chart.defaultArrangementId,
           existing.shepherdChartHash == chart.shepherdChartHash,
           orderNames(existing) == orderNames(chart),
           (existing.chordEdits ?? []).isEmpty {
            return .upToDate
        }
        return .rebuild
    }

    /// The song rebuilt from the chart: Shepherd's words, chords and order,
    /// with Shepherd's order the one it plays. Chords set by hand give way
    /// to the chart's; other arrangements (Anthem's, the operator's) stay.
    public static func rebuilt(_ existing: Presentation, with chart: Presentation) -> Presentation {
        var base = existing
        base.chordEdits = nil
        var result = ShepherdSongImport.replacing(base, with: chart)
        if let order = chart.defaultArrangementId, result.arrangements?.contains(where: { $0.id == order }) == true {
            result.defaultArrangementId = order
        }
        result.shepherdImportHash = ShepherdSongImport.fingerprint(result)
        return result
    }

    /// The song keeping its words (its chart leaves a part out): chords
    /// from the chart where its lines are in the chart, its own sections
    /// and order kept so nothing it sings goes missing. Reported, so the
    /// chart can be completed on Shepherd.
    public static func keepingWords(
        _ existing: Presentation, chart: Presentation, chartHash: String,
        song: ShepherdClient.SongDetail, arrangement: ShepherdClient.SongArrangement?
    ) -> (presentation: Presentation, missingSections: [String]) {
        var base = existing
        base.chordEdits = nil
        var result = ShepherdChordMatch.matching(base, to: chart).presentation
        result.shepherdSongId = song.id
        result.shepherdArrangementId = arrangement?.id
        result.shepherdChartHash = chartHash
        // Its words aren't Shepherd's, so plan sync never replaces them.
        result.shepherdImportHash = nil
        let missing = ShepherdArrangementSync.mapping(sequence: orderNames(chart), onto: result).missing
        return (result, missing)
    }

    /// The section names of a song's playing order.
    public static func orderNames(_ p: Presentation) -> [String] {
        let names = Dictionary((p.sections ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let order = p.arrangements?.first { $0.id == p.defaultArrangementId } ?? p.arrangements?.first
        return (order?.sectionIds ?? []).map { names[$0] ?? "?" }
    }
}
