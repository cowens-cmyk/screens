import AudioEngine
import PresenterCore
import SwiftUI

/// Audio leveling: every video brought in is measured (LoudnessMeter, in
/// the background), and one that is far from −16 LUFS, or a countdown with
/// no sound, is brought up in a card at the bottom of the window, never a
/// window in the way. Leveling only stores a gain on the media item
/// (levelGainDB), applied as it plays with a soft limiter; the file is never
/// changed, and Undo puts it back.
struct AudioLevelPrompt: Identifiable, Equatable {
    let id = UUID()
    var rows: [Row]

    struct Row: Identifiable, Equatable {
        var id: String
        var name: String
        var lufs: Double?
        var gain: Double?
        /// A countdown with no audio track, or nothing to hear.
        var silentCountdown: Bool
    }
}

extension AppModel {
    static let alwaysLevelKey = "audio.alwaysLevel"

    /// Measures these media items (videos only) and stores what it found;
    /// then, when `ask`, brings up the card for any that need a look.
    func checkAudioLevels(_ ids: [String], ask: Bool) async {
        var rows: [AudioLevelPrompt.Row] = []
        for id in ids {
            guard let item = media(id), item.mediaKind == .video,
                  let url = blobs?.url(forHash: item.fileHash)
            else { continue }
            let measured = try? await Task.detached(priority: .background) {
                try await LoudnessMeter.measure(url: url)
            }.value
            guard let result = measured else { continue }
            updateMedia(id) { media in
                media.hasAudio = result.hasAudio
                media.loudnessLUFS = result.integratedLUFS.map { ($0 * 10).rounded() / 10 }
                media.truePeakDB = result.truePeakDB.map { ($0 * 10).rounded() / 10 }
            }
            DiagnosticsStore.shared.note(
                "audio.level", detail: "\(item.name): \(result.integratedLUFS.map { String(format: "%.1f LUFS", $0) } ?? "no sound")")
            let silentCountdown = ServiceCountdown.isCountdownFolder(item.folder) && result.isSilent
            let off = LoudnessMeter.isOffTarget(lufs: result.integratedLUFS) && item.levelChoice == nil
            if silentCountdown || off {
                rows.append(.init(
                    id: id, name: item.name, lufs: result.integratedLUFS,
                    gain: off ? LoudnessMeter.levelingGain(lufs: result.integratedLUFS, truePeak: result.truePeakDB) : nil,
                    silentCountdown: silentCountdown))
            }
        }
        guard ask, !rows.isEmpty else { return }
        if UserDefaults.standard.bool(forKey: Self.alwaysLevelKey) {
            for row in rows where row.gain != nil { level(row.id) }
            rows = rows.filter(\.silentCountdown)
            guard !rows.isEmpty else { return }
        }
        audioLevelPrompt = AudioLevelPrompt(rows: rows)
    }

    /// Brings one item to −16 LUFS (its stored gain), from what was measured.
    func level(_ id: String) {
        guard let item = media(id),
              let gain = LoudnessMeter.levelingGain(lufs: item.loudnessLUFS, truePeak: item.truePeakDB)
        else { return }
        updateMedia(id) { media in
            media.levelGainDB = gain
            media.levelChoice = "leveled"
        }
    }

    func leaveLevel(_ id: String) {
        updateMedia(id) { $0.levelChoice = "left" }
    }

    func undoLeveling(_ id: String) {
        updateMedia(id) { media in
            media.levelGainDB = nil
            media.levelChoice = "left"
        }
    }

    /// Countdown and video choices say so when a video has no sound.
    func isSilent(_ item: MediaItem) -> Bool {
        if item.hasAudio == false { return true }
        if let lufs = item.loudnessLUFS { return lufs < LoudnessMeter.silentBelow }
        return false
    }
}

/// The card: what was measured, and Level It / Leave As Is / Always Level.
struct AudioLevelCard: View {
    let model: AppModel
    let prompt: AudioLevelPrompt

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Audio check", systemImage: "waveform")
                    .font(.headline)
                Spacer()
                Button { model.audioLevelPrompt = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Close; nothing changes")
            }
            ForEach(prompt.rows) { row in
                HStack(spacing: 6) {
                    Image(systemName: row.silentCountdown ? "speaker.slash.fill" : "speaker.wave.2")
                        .foregroundStyle(row.silentCountdown ? Color.red : .secondary)
                    Text(row.name).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(describe(row))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(row.silentCountdown ? Color.red : .secondary)
                }
            }
            if prompt.rows.contains(where: \.silentCountdown) {
                Text("A countdown with no sound plays silent in the room and on the livestream.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if prompt.rows.contains(where: { $0.gain != nil }) {
                HStack {
                    Button("Level It") {
                        for row in prompt.rows where row.gain != nil { model.level(row.id) }
                        model.audioLevelPrompt = nil
                    }
                    .keyboardShortcut(.defaultAction)
                    Button("Leave As Is") {
                        for row in prompt.rows where row.gain != nil { model.leaveLevel(row.id) }
                        model.audioLevelPrompt = nil
                    }
                    Button("Always Level") {
                        UserDefaults.standard.set(true, forKey: AppModel.alwaysLevelKey)
                        for row in prompt.rows where row.gain != nil { model.level(row.id) }
                        model.audioLevelPrompt = nil
                    }
                    .help("Level everything brought in from now on without asking")
                }
                Text("Leveling sets a volume on the item (to −16 LUFS, peaks under −1 dB); the file isn't changed. Undo it in Media Settings.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(width: 380)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
    }

    private func describe(_ row: AudioLevelPrompt.Row) -> String {
        if row.silentCountdown { return "No sound" }
        guard let lufs = row.lufs else { return "" }
        let word = lufs < LoudnessMeter.target ? "quiet" : "loud"
        let gain = row.gain.map { String(format: " → %+.1f dB", $0) } ?? ""
        return String(format: "%.1f LUFS (%@)%@", lufs, word, gain)
    }
}

/// Media Settings: the measured level and the leveling, with Level / Undo.
struct AudioLevelSection: View {
    let model: AppModel
    let mediaID: String
    @State private var measuring = false

    var body: some View {
        if let item = model.media(mediaID), item.mediaKind == .video {
            HStack(spacing: 10) {
                Image(systemName: model.isSilent(item) ? "speaker.slash.fill" : "speaker.wave.2")
                    .foregroundStyle(model.isSilent(item) ? Color.red : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(levelText(item)).font(.callout)
                    if let gain = item.levelGainDB {
                        Text(String(format: "Leveled %+.1f dB", gain)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if measuring {
                    ProgressView().controlSize(.small)
                } else if item.levelGainDB != nil {
                    Button("Undo Leveling") { model.undoLeveling(mediaID) }
                } else if LoudnessMeter.levelingGain(lufs: item.loudnessLUFS, truePeak: item.truePeakDB) != nil {
                    Button("Level to −16") { model.level(mediaID) }
                }
                Button("Measure") {
                    measuring = true
                    Task { await model.checkAudioLevels([mediaID], ask: false); measuring = false }
                }
                .disabled(measuring)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private func levelText(_ item: MediaItem) -> String {
        if item.hasAudio == false { return "No sound" }
        guard let lufs = item.loudnessLUFS else { return "Audio level not measured yet" }
        let peak = item.truePeakDB.map { String(format: ", peak %.1f dB", $0) } ?? ""
        return String(format: "%.1f LUFS%@", lufs, peak)
    }
}
