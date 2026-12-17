import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Decodes a camera's pictures on the Mac's video hardware, into the same
/// kind of frames the app's videos use.
final class H264Decoder {
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var sps: Data?
    private var pps: Data?
    /// After a picture fails, the ones that build on it would come out torn.
    private var needsKey = true

    /// What the hardware said about one picture. It's filled in before the
    /// call that asked returns, so nothing else reads it meanwhile.
    private final class Answer: @unchecked Sendable {
        var frame: CVPixelBuffer?
        var failed = false
    }

    deinit { reset() }

    func reset() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        format = nil
        needsKey = true
    }

    func decode(_ picture: H264Picture, sps: Data, pps: Data) -> CVPixelBuffer? {
        if session == nil || sps != self.sps || pps != self.pps {
            reset()
            guard open(sps: sps, pps: pps) else { return nil }
        }
        guard picture.isKey || !needsKey else { return nil }
        guard let session, let format, let sample = Self.sample(picture, format: format) else { return nil }
        let answer = Answer()
        // No asynchronous flag, so the frame is here when the call returns.
        let status = VTDecompressionSessionDecodeFrame(
            session, sampleBuffer: sample, flags: [._1xRealTimePlayback], infoFlagsOut: nil
        ) { result, _, image, _, _ in
            answer.frame = result == noErr ? image : nil
            answer.failed = result != noErr
        }
        if status != noErr || answer.failed {
            reset()
            return nil
        }
        needsKey = false
        if let frame = answer.frame { Self.nameColors(of: frame) }
        return answer.frame
    }

    private func open(sps: Data, pps: Data) -> Bool {
        var format: CMFormatDescription?
        let made = sps.withUnsafeBytes { spsBytes in
            pps.withUnsafeBytes { ppsBytes -> OSStatus in
                guard let first = spsBytes.bindMemory(to: UInt8.self).baseAddress,
                      let second = ppsBytes.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2,
                    parameterSetPointers: [first, second], parameterSetSizes: [sps.count, pps.count],
                    nalUnitHeaderLength: 4, formatDescriptionOut: &format)
            }
        }
        guard made == noErr, let format else { return false }
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: [
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            ],
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var session: VTDecompressionSession?
        guard VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault, formatDescription: format, decoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary, outputCallback: nil,
            decompressionSessionOut: &session) == noErr, let session
        else { return false }
        VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        self.session = session
        self.format = format
        self.sps = sps
        self.pps = pps
        return true
    }

    private static func sample(_ picture: H264Picture, format: CMVideoFormatDescription) -> CMSampleBuffer? {
        var data = Data(capacity: picture.units.reduce(0) { $0 + $1.count + 4 })
        for unit in picture.units {
            withUnsafeBytes(of: UInt32(unit.count).bigEndian) { data.append(contentsOf: $0) }
            data.append(unit)
        }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: data.count,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: data.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
            let block
        else { return nil }
        let copied = data.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(
                with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count)
        }
        guard copied == noErr else { return nil }
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: CMTimeValue(picture.timestamp), timescale: 90_000),
            decodeTimeStamp: .invalid)
        var size = data.count
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
            sampleSizeArray: &size, sampleBufferOut: &sample) == noErr
        else { return nil }
        return sample
    }

    /// Some cameras don't say which colors they send. They are HD cameras,
    /// so HD's.
    private static func nameColors(of frame: CVPixelBuffer) {
        for (key, value) in [
            (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
            (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2),
        ] where !CVBufferHasAttachment(frame, key) {
            CVBufferSetAttachment(frame, key, value, .shouldPropagate)
        }
    }
}
