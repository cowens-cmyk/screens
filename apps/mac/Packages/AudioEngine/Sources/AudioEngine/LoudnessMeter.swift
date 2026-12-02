import Accelerate
import AVFoundation
import Foundation

/// How loud a piece of media is, the way broadcasters and streaming
/// services measure it (ITU-R BS.1770 / EBU R128): integrated loudness in
/// LUFS, gated so silence doesn't pull it down, and the true peak (between
/// samples, 4× oversampled) in dBTP. Screens levels media to
/// `LoudnessMeter.target` with peaks kept under `peakCeiling`.
public struct LoudnessMeter: Sendable {
    public static let target: Double = -16
    public static let peakCeiling: Double = -1
    /// Quieter than this, a file counts as silent (a countdown with no sound).
    public static let silentBelow: Double = -50

    public struct Result: Equatable, Sendable {
        public var hasAudio: Bool
        /// Nil when there's audio but nothing above the −70 LUFS gate.
        public var integratedLUFS: Double?
        public var truePeakDB: Double?

        public init(hasAudio: Bool, integratedLUFS: Double?, truePeakDB: Double?) {
            self.hasAudio = hasAudio
            self.integratedLUFS = integratedLUFS
            self.truePeakDB = truePeakDB
        }

        /// No audio track, or one with nothing to hear.
        public var isSilent: Bool {
            guard hasAudio, let lufs = integratedLUFS else { return true }
            return lufs < LoudnessMeter.silentBelow
        }
    }

    /// The gain that brings media to the target: lowered when needed so its
    /// true peak stays at the ceiling (a little over is the limiter's job).
    /// Nil for silent media.
    public static func levelingGain(lufs: Double?, truePeak: Double?) -> Double? {
        guard let lufs, lufs >= silentBelow else { return nil }
        var gain = target - lufs
        if let truePeak, truePeak + gain > peakCeiling + 3 {
            gain = peakCeiling + 3 - truePeak
        }
        return (gain * 10).rounded() / 10
    }

    /// Far enough from the target to be worth asking about.
    public static func isOffTarget(lufs: Double?) -> Bool {
        guard let lufs, lufs >= silentBelow else { return false }
        return abs(lufs - target) > 2
    }

    // MARK: Measuring

    private var channels: Int
    private let sampleRate: Double
    private var shelf: [Biquad]
    private var highPass: [Biquad]
    /// Energy of each 100 ms step, summed over channels.
    private var steps: [Double] = []
    private var stepEnergy: Double = 0
    private var stepFill = 0
    private let stepLength: Int
    private var peak: Float = 0
    private var history: [[Float]]

    public init(sampleRate: Double, channels: Int) {
        self.sampleRate = sampleRate
        self.channels = max(1, channels)
        stepLength = max(1, Int(sampleRate / 10))
        shelf = Array(repeating: Biquad.shelf(sampleRate), count: self.channels)
        highPass = Array(repeating: Biquad.highPass(sampleRate), count: self.channels)
        history = Array(repeating: Array(repeating: 0, count: Oversampler.taps), count: self.channels)
    }

    /// Feeds non-interleaved float samples, one array per channel.
    public mutating func add(_ channelSamples: [[Float]]) {
        guard let frames = channelSamples.first?.count, frames > 0 else { return }
        var filtered = [[Float]](repeating: [], count: channels)
        for c in 0 ..< min(channels, channelSamples.count) {
            let input = channelSamples[c]
            var stage = [Float](repeating: 0, count: frames)
            shelf[c].process(input, into: &stage)
            var out = [Float](repeating: 0, count: frames)
            highPass[c].process(stage, into: &out)
            filtered[c] = out
            peak = max(peak, Oversampler.truePeak(input, history: &history[c]))
        }
        var index = 0
        while index < frames {
            let take = min(stepLength - stepFill, frames - index)
            for c in 0 ..< channels where !filtered[c].isEmpty {
                var sum: Float = 0
                filtered[c].withUnsafeBufferPointer { buffer in
                    vDSP_svesq(buffer.baseAddress! + index, 1, &sum, vDSP_Length(take))
                }
                stepEnergy += Double(sum)
            }
            stepFill += take
            index += take
            if stepFill == stepLength {
                steps.append(stepEnergy / Double(stepLength))
                stepEnergy = 0
                stepFill = 0
            }
        }
    }

    /// The loudness of everything fed so far.
    public func result() -> Result {
        // 400 ms blocks, 75% overlap: four 100 ms steps each.
        var blocks: [Double] = []
        if steps.count >= 4 {
            for start in 0 ... (steps.count - 4) {
                blocks.append((steps[start] + steps[start + 1] + steps[start + 2] + steps[start + 3]) / 4)
            }
        }
        func lufs(_ energy: Double) -> Double { -0.691 + 10 * log10(energy) }
        let absolute = blocks.filter { $0 > 0 && lufs($0) > -70 }
        var integrated: Double?
        if !absolute.isEmpty {
            let relativeGate = lufs(absolute.reduce(0, +) / Double(absolute.count)) - 10
            let gated = absolute.filter { lufs($0) > relativeGate }
            if !gated.isEmpty { integrated = lufs(gated.reduce(0, +) / Double(gated.count)) }
        }
        let peakDB = peak > 0 ? 20 * log10(Double(peak)) : nil
        return Result(hasAudio: true, integratedLUFS: integrated, truePeakDB: peakDB)
    }

    /// Reads a media file's first audio track and measures it. Slow for a
    /// long file: call it off the main thread, at background priority.
    public static func measure(url: URL) async throws -> Result {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            return Result(hasAudio: false, integratedLUFS: nil, truePeakDB: nil)
        }
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        var meter: LoudnessMeter?
        while let sample = output.copyNextSampleBuffer() {
            guard let format = CMSampleBufferGetFormatDescription(sample),
                  let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
                  let block = CMSampleBufferGetDataBuffer(sample)
            else { continue }
            let channels = Int(asbd.mChannelsPerFrame)
            if meter == nil { meter = LoudnessMeter(sampleRate: asbd.mSampleRate, channels: channels) }
            var length = 0
            var pointer: UnsafeMutablePointer<CChar>?
            guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length,
                                              dataPointerOut: &pointer) == noErr, let pointer else { continue }
            let frames = length / (MemoryLayout<Float>.size * max(channels, 1))
            let interleaved = UnsafeRawPointer(pointer).assumingMemoryBound(to: Float.self)
            var split = [[Float]](repeating: [Float](repeating: 0, count: frames), count: channels)
            for c in 0 ..< channels {
                split[c].withUnsafeMutableBufferPointer { out in
                    cblas_scopy(Int32(frames), interleaved + c, Int32(channels), out.baseAddress!, 1)
                }
            }
            meter?.add(split)
            if Task.isCancelled { reader.cancelReading(); throw CancellationError() }
        }
        guard reader.status == .completed || reader.status == .reading else {
            throw reader.error ?? CocoaError(.fileReadCorruptFile)
        }
        return meter?.result() ?? Result(hasAudio: true, integratedLUFS: nil, truePeakDB: nil)
    }
}

/// One second-order filter section, with its state.
struct Biquad: Sendable {
    var b0: Double, b1: Double, b2: Double, a1: Double, a2: Double
    var z1: Double = 0, z2: Double = 0

    /// BS.1770's first stage: a high shelf, +4 dB above about 1.7 kHz.
    static func shelf(_ fs: Double) -> Biquad {
        let f0 = 1681.974450955533, gain = 3.999843853973347, q = 0.7071752369554196
        let k = tan(.pi * f0 / fs)
        let vh = pow(10, gain / 20)
        let vb = pow(vh, 0.4996667741545416)
        let a0 = 1 + k / q + k * k
        return Biquad(
            b0: (vh + vb * k / q + k * k) / a0, b1: 2 * (k * k - vh) / a0, b2: (vh - vb * k / q + k * k) / a0,
            a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
    }

    /// The second stage: a high-pass at about 38 Hz.
    static func highPass(_ fs: Double) -> Biquad {
        let f0 = 38.13547087602444, q = 0.5003270373238773
        let k = tan(.pi * f0 / fs)
        let a0 = 1 + k / q + k * k
        return Biquad(b0: 1, b1: -2, b2: 1, a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
    }

    mutating func process(_ input: [Float], into output: inout [Float]) {
        for i in input.indices {
            let x = Double(input[i])
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            output[i] = Float(y)
        }
    }
}

/// True peak: the samples, and the points between them a 4× oversampling
/// would draw (a windowed-sinc interpolator), so a peak that falls between
/// two samples is caught.
enum Oversampler {
    static let taps = 16
    /// For each of the three in-between phases, `taps * 2` coefficients.
    static let kernels: [[Float]] = (1 ... 3).map { phase in
        let offset = Double(phase) / 4
        return (0 ..< taps * 2).map { i in
            let x = Double(i - taps + 1) - offset
            let sinc = x == 0 ? 1 : sin(.pi * x) / (.pi * x)
            let window = 0.5 + 0.5 * cos(.pi * x / Double(taps))
            return Float(sinc * window)
        }
    }

    /// The largest absolute value, samples and in-between points, carrying
    /// the last `taps` samples of each call into the next.
    static func truePeak(_ samples: [Float], history: inout [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var magnitude: Float = 0
        vDSP_maxmgv(samples, 1, &magnitude, vDSP_Length(samples.count))
        let joined = history + samples
        let length = joined.count - taps * 2 + 1
        if length > 0 {
            var out = [Float](repeating: 0, count: length)
            for kernel in kernels {
                vDSP_conv(joined, 1, kernel.reversed(), 1, &out, 1, vDSP_Length(length), vDSP_Length(taps * 2))
                var m: Float = 0
                vDSP_maxmgv(out, 1, &m, vDSP_Length(length))
                magnitude = max(magnitude, m)
            }
        }
        history = Array(joined.suffix(taps))
        return magnitude
    }
}
