import Foundation

/// One picture, ready to decode: its NAL units in order.
struct H264Picture: Equatable {
    var units: [Data]
    var timestamp: UInt32
    /// Whether it decodes on its own (a key frame).
    var isKey: Bool
}

/// Puts a camera's RTP packets back together into pictures. After a lost
/// packet nothing is handed on until the next key frame, so a torn picture
/// never reaches the screens.
struct H264Assembler {
    private(set) var sps: Data?
    private(set) var pps: Data?
    private var units: [Data] = []
    private var fragment: Data?
    private var timestamp: UInt32?
    private var lastSequence: UInt16?
    private var needsKey = true

    init(parameterSets: [Data] = []) {
        for set in parameterSets { noteParameterSet(set) }
    }

    private mutating func noteParameterSet(_ unit: Data) {
        guard let first = unit.first else { return }
        switch first & 0x1F {
        case 7: sps = unit
        case 8: pps = unit
        default: break
        }
    }

    /// Takes one packet; the pictures it completes, oldest first.
    mutating func take(_ packet: Data) -> [H264Picture] {
        let bytes = [UInt8](packet)
        guard bytes.count > 12, bytes[0] >> 6 == 2 else { return [] }
        let marker = bytes[1] & 0x80 != 0
        let sequence = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
        let stamp = bytes[4..<8].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        var start = 12 + Int(bytes[0] & 0x0F) * 4
        if bytes[0] & 0x10 != 0 {
            guard bytes.count >= start + 4 else { return [] }
            start += 4 + (Int(bytes[start + 2]) << 8 | Int(bytes[start + 3])) * 4
        }
        var end = bytes.count
        if bytes[0] & 0x20 != 0, let padding = bytes.last { end -= Int(padding) }
        guard start < end else { return [] }

        if let lastSequence, sequence != lastSequence &+ 1 { lose() }
        lastSequence = sequence

        var done: [H264Picture] = []
        if let timestamp, timestamp != stamp, let picture = finish() { done.append(picture) }
        timestamp = stamp
        unpack(bytes[start..<end])
        if marker, let picture = finish() { done.append(picture) }
        return done
    }

    private mutating func lose() {
        units = []
        fragment = nil
        needsKey = true
    }

    private mutating func unpack(_ payload: ArraySlice<UInt8>) {
        guard let header = payload.first else { return }
        let base = payload.startIndex
        switch header & 0x1F {
        case 1...23:
            add(Data(payload))
        case 24:
            var at = base + 1
            while at + 2 <= payload.endIndex {
                let size = Int(payload[at]) << 8 | Int(payload[at + 1])
                at += 2
                guard size > 0, at + size <= payload.endIndex else { return }
                add(Data(payload[at..<(at + size)]))
                at += size
            }
        case 28:
            guard payload.count > 2 else { return }
            let piece = payload[base + 1]
            if piece & 0x80 != 0 {
                fragment = Data([header & 0xE0 | piece & 0x1F])
            }
            guard fragment != nil else { return }
            fragment?.append(contentsOf: payload[(base + 2)...])
            if piece & 0x40 != 0, let whole = fragment {
                fragment = nil
                add(whole)
            }
        default:
            break
        }
    }

    private mutating func add(_ unit: Data) {
        guard let first = unit.first else { return }
        switch first & 0x1F {
        case 7, 8: noteParameterSet(unit)
        // Slices and the notes that come with them. Delimiters and filler
        // carry no picture.
        case 1...6: units.append(unit)
        default: break
        }
    }

    private mutating func finish() -> H264Picture? {
        defer {
            units = []
            fragment = nil
        }
        guard let timestamp, units.contains(where: { (1...5).contains($0[0] & 0x1F) }) else { return nil }
        let isKey = units.contains { $0[0] & 0x1F == 5 }
        if needsKey {
            guard isKey, sps != nil, pps != nil else { return nil }
            needsKey = false
        }
        return H264Picture(units: units, timestamp: timestamp, isKey: isKey)
    }
}
