import AVFoundation
import Testing
@testable import MediaEngine

/// The leveling gain: exact below −1 dBFS, eased toward full scale above,
/// never past it.
struct VideoAudioGainTests {
    func apply(_ samples: [Float], gain: Float) -> [Float] {
        var data = samples
        return data.withUnsafeMutableBytes { raw -> [Float] in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 1, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
            VideoAudioTap.applyGain(UnsafeMutableAudioBufferListPointer(&list), frames: samples.count, gain: gain)
            return Array(raw.bindMemory(to: Float.self))
        }
    }

    @Test func quietSamplesGetTheExactGain() {
        let out = apply([0.1, -0.2], gain: 2)
        #expect(abs(out[0] - 0.2) < 1e-6)
        #expect(abs(out[1] + 0.4) < 1e-6)
    }

    @Test func loudSamplesNeverClip() {
        let out = apply([0.8, -0.9, 1.0], gain: 4)
        for value in out { #expect(abs(value) < 1.0) }
        #expect(out[0] > 0.891, "above the knee it still gets louder")
    }

    @Test func unityChangesNothing() {
        #expect(apply([0.5, -1.0], gain: 1) == [0.5, -1.0])
    }
}
