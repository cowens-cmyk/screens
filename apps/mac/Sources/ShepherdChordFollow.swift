import AppKit
import Foundation
import PresenterCore

/// Keeps every Shepherd song's stage chords on its chart's words without
/// anyone asking (ShepherdChordMatch.following). Words cut from one slide
/// and pasted on another, or typed over, left their chords behind, and an
/// edited song no longer takes its chart whole, so the band read a stage
/// with chords missing. A song edited on this Mac is checked once the edits
/// have stopped for a moment, and every planned song on each Shepherd check
/// (refreshSongs). Words, slides and chords set by hand stay as they are.
///
/// Never while the song is on screen: it's done as soon as it's off.
@MainActor
final class ShepherdChordFollower {
    static let shared = ShepherdChordFollower()

    /// How long a song's edits have to have stopped.
    static let quiet: TimeInterval = 12
    /// With the cursor still in a text box, this long instead.
    static let quietWhileTyping: TimeInterval = 90
    static let tick: TimeInterval = 4
    /// Shepherd didn't answer: asked again this much later.
    static let retry: TimeInterval = 120
    static let attempts = 5

    private weak var model: AppModel?
    private weak var controls: ServiceControls?
    private var observer: LibraryBatchObservers.Token?
    private var edited: [String: Date] = [:]
    private var failures: [String: Int] = [:]
    private var loop: Task<Void, Never>?
    /// What each song and its chart were when they last matched, so a song
    /// nothing happened to costs a hash instead of a match.
    private var matched: [String: String] = [:]

    func attach(_ model: AppModel, controls: ServiceControls?) {
        self.model = model
        self.controls = controls
        guard observer == nil else { return }
        observer = model.batchObservers.add { [weak self] batch in
            for change in batch.changes where change.kind == .presentation {
                switch change.origin {
                case .local:
                    if let song = change.value(as: Presentation.self) { self?.noteEdit(song) }
                case .deleted:
                    self?.edited[change.id] = nil
                    self?.matched[change.id] = nil
                case .landed:
                    break
                }
            }
        }
    }

    private func noteEdit(_ song: Presentation) {
        guard song.presentationKind == .song, song.shepherdSongId != nil,
              ShepherdSync.shared.importSongs, ShepherdSync.shared.isConfigured else { return }
        edited[song.id] = Date()
        failures[song.id] = nil
        start()
    }

    /// Runs only while an edited song waits.
    private func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.tick))
                guard let self, !self.edited.isEmpty else { break }
                await self.checkEdited()
            }
            self?.loop = nil
            if self?.edited.isEmpty == false { self?.start() }
        }
    }

    /// Edited too lately to touch: someone may be in the middle of it.
    func isBeingEdited(_ id: String, now: Date = Date()) -> Bool {
        guard let last = edited[id] else { return false }
        let typing = NSApp.isActive && NSApp.keyWindow?.firstResponder is NSText
        return now.timeIntervalSince(last) < (typing ? Self.quietWhileTyping : Self.quiet)
    }

    private func checkEdited() async {
        guard let model else { return }
        for id in Array(edited.keys) {
            guard let since = edited[id], !isBeingEdited(id), controls?.livePresentationID != id else { continue }
            guard let song = try? await model.client.loadValue(Presentation.self, id: id),
                  let songID = song.shepherdSongId else {
                edited[id] = nil
                continue
            }
            guard let detail = try? await ShepherdSync.shared.client.song(id: songID) else {
                let count = failures[id, default: 0] + 1
                failures[id] = count
                // After that the ten-minute check has it.
                edited[id] = count < Self.attempts ? Date().addingTimeInterval(Self.retry - Self.quiet) : nil
                continue
            }
            // Edited again while Shepherd answered: the next look has it.
            guard edited[id] == since else { continue }
            edited[id] = nil
            await follow(song, detail: detail, model: model)
        }
    }

    /// Puts `song`'s chords back on its chart's words. Returns the song as
    /// written, nil when nothing was (already right, on screen, being
    /// edited, or no chart).
    @discardableResult
    func follow(_ song: Presentation, detail: ShepherdClient.SongDetail, model: AppModel) async -> Presentation? {
        guard song.presentationKind == .song, controls?.livePresentationID != song.id, !isBeingEdited(song.id)
        else { return nil }
        let arrangement = ShepherdSongImport.trackedArrangement(of: detail, id: song.shepherdArrangementId)
        let options = ShepherdSync.shared.importOptions(playingKey: nil, model: model, themeId: song.themeId)
        let seen = matched[song.id]
        // Off the main thread: a long song lined up with its chart is work
        // the slide clicks shouldn't wait for.
        let found = await Task.detached(priority: .utility) { () -> (state: String, chart: Presentation?, next: Presentation?) in
            let state = Self.state(song, detail: detail, arrangement: arrangement)
            guard state != seen,
                  let chart = ShepherdSongImport.presentation(song: detail, arrangement: arrangement, options: options)
            else { return (state, nil, nil) }
            return (state, chart, ShepherdChordMatch.following(song, chart: chart))
        }.value
        guard let chart = found.chart, let next = found.next else {
            matched[song.id] = found.state
            return nil
        }
        // On screen or edited meanwhile: left for the next look.
        guard controls?.livePresentationID != song.id, !isBeingEdited(song.id) else { return nil }
        let task = model.updatePresentation(song.id) { current in
            // Only over the song as it was read: an edit made meanwhile wins.
            guard current.slides == song.slides, current.chordEdits == song.chordEdits else { return }
            // A song still as Shepherd imported it stays that way, so it
            // keeps taking its chart's changes whole.
            let asImported = current.shepherdImportHash != nil
                && current.shepherdImportHash == ShepherdSongImport.fingerprint(current)
            current.slides = next.slides
            if asImported { current.shepherdImportHash = ShepherdSongImport.fingerprint(current) }
        }
        guard (try? await task.value) != nil else { return nil }
        let lines = ShepherdChordMatch.matching(song, to: chart, keepingWords: true)
        DiagnosticsStore.shared.note(
            "shepherd.chordsFollowed",
            detail: "\(song.name): \(lines.changedLines) lines, \(lines.chordOnlySlides) chord-only; \(lines.examples.prefix(3).joined(separator: "; "))")
        return next
    }

    nonisolated private static func state(
        _ song: Presentation, detail: ShepherdClient.SongDetail, arrangement: ShepherdClient.SongArrangement?
    ) -> String {
        ShepherdSongImport.fingerprint(song) + "|" + ShepherdSongImport.chartHash(song: detail, arrangement: arrangement)
            + "|\(song.chordEdits?.count ?? 0)"
    }
}
