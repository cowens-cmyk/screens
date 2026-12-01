import AudioEngine
import SwiftUI

// MARK: Levels

/// The top bar's Levels meter: how loud the media playing right now is,
/// video sound on the top bar and music (audio playlists) on the bottom,
/// after their faders. Green is comfortable, yellow is loud (over −12 dB),
/// red is close to clipping (over −3 dB). A click opens a bigger meter with
/// readouts in dB.
///
/// It measures only while it's on screen, about 20 times a second, and
/// never opens a microphone (AudioMixerController.setMediaMetering).
struct TopBarLevelsCell: View {
    let mixer: AudioMixerController
    @State private var open = false

    private static let tick = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()

    var body: some View {
        Button { open.toggle() } label: {
            TopBarCellLabel(title: "Levels") {
                VStack(spacing: 3) {
                    LevelBar(meter: mixer.mediaVideoMeter)
                    LevelBar(meter: mixer.mediaMusicMeter)
                }
                .frame(width: 34, height: 11)
            }
        }
        .buttonStyle(TopBarButtonStyle())
        .help("Sound levels of the media playing: video on top, music below. Green is fine, yellow is loud, red is about to clip. Click for dB.")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            MediaLevelsPanel(mixer: mixer)
        }
        .onAppear { mixer.setMediaMetering(true) }
        .onDisappear { mixer.setMediaMetering(false) }
        .onReceive(Self.tick) { _ in mixer.refreshMediaMeters() }
    }
}

/// The bigger meter: one row for video sound, one for music, each with its
/// level in dB, and the loudest peak held until it's clicked or three
/// seconds of silence.
private struct MediaLevelsPanel: View {
    let mixer: AudioMixerController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Media Levels").font(.headline)
            row("Video", systemImage: "film", meter: mixer.mediaVideoMeter)
            row("Music", systemImage: "music.note", meter: mixer.mediaMusicMeter)
            LevelScale().frame(width: 260).padding(.leading, 70)
            HStack {
                Text("Peak")
                    .foregroundStyle(.secondary)
                Button(Self.decibelText(mixer.mediaPeakHold)) { mixer.resetMediaPeakHold() }
                    .buttonStyle(.plain)
                    .font(.callout.monospacedDigit().weight(.semibold))
                    .foregroundStyle(Self.color(forLinear: mixer.mediaPeakHold))
                    .help("The loudest moment so far. Click to clear.")
                Spacer()
                Text("After the faders")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(16)
        .frame(width: 420)
    }

    private func row(_ title: String, systemImage: String, meter: MeterBallistics) -> some View {
        HStack(spacing: 8) {
            Label(title, systemImage: systemImage)
                .frame(width: 62, alignment: .leading)
            LevelBar(meter: meter)
                .frame(width: 260, height: 10)
            Text(Self.decibelText(meter.peak))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
        }
    }

    static func decibelText(_ linear: Float) -> String {
        let db = AudioLevel.decibels(linear)
        guard db.isFinite, db > -90 else { return "−∞ dB" }
        return String(format: "%.1f dB", db).replacingOccurrences(of: "-", with: "−")
    }

    static func color(forLinear linear: Float) -> Color {
        LevelBar.color(decibels: AudioLevel.decibels(linear))
    }
}

/// One meter bar: the average level filled in, the peak as a thin line.
struct LevelBar: View {
    let meter: MeterBallistics

    static let loud: Float = -12
    static let hot: Float = -3

    static func color(decibels db: Float) -> Color {
        if db > hot { return .red }
        if db > loud { return .yellow }
        return .green
    }

    var body: some View {
        Canvas { context, size in
            let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: size.height / 2)
            context.fill(track, with: .color(.primary.opacity(0.14)))
            let rms = CGFloat(AudioLevel.meterFraction(meter.rms))
            let peak = CGFloat(AudioLevel.meterFraction(meter.peak))
            guard rms > 0 || peak > 0 else { return }
            context.clip(to: track)
            // The fill is green, then yellow past −12 dB, then red past −3.
            let loudX = CGFloat(AudioLevel.meterFraction(decibels: Self.loud)) * size.width
            let hotX = CGFloat(AudioLevel.meterFraction(decibels: Self.hot)) * size.width
            let filled = rms * size.width
            let bands: [(from: CGFloat, to: CGFloat, color: Color)] = [
                (0, loudX, .green), (loudX, hotX, .yellow), (hotX, size.width, .red),
            ]
            for band in bands where filled > band.from {
                let width = min(filled, band.to) - band.from
                context.fill(Path(CGRect(x: band.from, y: 0, width: width, height: size.height)),
                             with: .color(band.color))
            }
            if peak > 0 {
                let x = min(peak * size.width, size.width - 1.5)
                context.fill(Path(CGRect(x: x, y: 0, width: 1.5, height: size.height)),
                             with: .color(Self.color(decibels: AudioLevel.decibels(meter.peak))))
            }
        }
        .accessibilityLabel("Level")
        .accessibilityValue(PanelText.db(meter.peak))
    }

    private enum PanelText {
        static func db(_ linear: Float) -> String {
            let db = AudioLevel.decibels(linear)
            return db.isFinite ? String(format: "%.0f decibels", db) : "silent"
        }
    }
}

/// The dB marks under the bigger meter.
private struct LevelScale: View {
    private let marks: [Float] = [-60, -24, -12, -6, -3, 0]

    var body: some View {
        GeometryReader { geometry in
            ForEach(marks, id: \.self) { mark in
                Text(mark == 0 ? "0" : String(format: "%.0f", mark).replacingOccurrences(of: "-", with: "−"))
                    .font(.system(size: 9).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .fixedSize()
                    .position(x: CGFloat(AudioLevel.meterFraction(decibels: mark)) * geometry.size.width, y: 5)
            }
        }
        .frame(height: 10)
    }
}
