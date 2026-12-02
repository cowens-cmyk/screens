import Foundation
import Testing
@testable import AudioEngine

struct LoudnessMeterTests {
    func sine(amplitude: Float, seconds: Double = 5, rate: Double = 48_000, frequency: Double = 1_000) -> [[Float]] {
        let frames = Int(seconds * rate)
        let wave = (0 ..< frames).map { amplitude * Float(sin(2 * .pi * frequency * Double($0) / rate)) }
        return [wave, wave]
    }

    func measure(_ channels: [[Float]], rate: Double = 48_000) -> LoudnessMeter.Result {
        var meter = LoudnessMeter(sampleRate: rate, channels: 2)
        // In chunks, as a file is read.
        let frames = channels[0].count
        var start = 0
        while start < frames {
            let end = min(start + 4_096, frames)
            meter.add(channels.map { Array($0[start ..< end]) })
            start = end
        }
        return meter.result()
    }

    @Test func aFullScaleSineReadsMinusThree() throws {
        let result = measure(sine(amplitude: 1))
        let lufs = try #require(result.integratedLUFS)
        // Stereo 1 kHz full scale: −3.01 + 3.01 for two channels ≈ 0? BS.1770
        // sums channel energies, so two channels at −3.01 each read 0 LUFS.
        #expect(abs(lufs - 0.0) < 0.3, "read \(lufs)")
        #expect(abs((result.truePeakDB ?? -99) - 0) < 0.3)
    }

    @Test func quieterBy20dBReads20dBLower() throws {
        let loud = try #require(measure(sine(amplitude: 1)).integratedLUFS)
        let quiet = try #require(measure(sine(amplitude: 0.1)).integratedLUFS)
        #expect(abs((loud - quiet) - 20) < 0.3)
    }

    @Test func worksAt44k() throws {
        let lufs = try #require(measure(sine(amplitude: 0.5, rate: 44_100), rate: 44_100).integratedLUFS)
        #expect(abs(lufs - (20 * log10(0.5))) < 0.3, "read \(lufs)")
    }

    @Test func silenceIsSilent() {
        let result = measure([[Float](repeating: 0, count: 96_000), [Float](repeating: 0, count: 96_000)])
        #expect(result.integratedLUFS == nil)
        #expect(result.isSilent)
        #expect(LoudnessMeter.Result(hasAudio: false, integratedLUFS: nil, truePeakDB: nil).isSilent)
    }

    @Test func levelingGainAimsAtMinusSixteenWithinThePeak() {
        #expect(LoudnessMeter.levelingGain(lufs: -24, truePeak: -10) == 8)
        #expect(LoudnessMeter.levelingGain(lufs: -10, truePeak: 0) == -6)
        // A quiet file with a high peak: raised only until the peak sits 3 dB
        // over the ceiling, which the limiter takes.
        #expect(LoudnessMeter.levelingGain(lufs: -30, truePeak: -2) == 4)
        #expect(LoudnessMeter.levelingGain(lufs: -60, truePeak: -40) == nil)
        #expect(LoudnessMeter.isOffTarget(lufs: -24))
        #expect(!LoudnessMeter.isOffTarget(lufs: -15))
    }
}
