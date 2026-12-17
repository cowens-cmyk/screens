import Foundation

/// One answer from the camera on its control conversation.
struct RTSPResponse: Equatable {
    var status: Int
    /// Header names in lower case.
    var headers: [String: String]
    var body: Data

    init?(head: String, body: Data) {
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ", maxSplits: 2)
        guard first.count >= 2, first[0].hasPrefix("RTSP/"), let status = Int(first[1]) else { return nil }
        self.status = status
        self.body = body
        headers = Self.headers(lines)
    }

    static func headers(_ lines: [String]) -> [String: String] {
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return headers
    }

    /// The session's name, and how many seconds it lasts without a word
    /// from this end.
    var session: (id: String, timeout: Double)? {
        guard let value = headers["session"] else { return nil }
        let parts = value.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let id = parts.first, !id.isEmpty else { return nil }
        let timeout = parts.dropFirst()
            .first { $0.lowercased().hasPrefix("timeout=") }
            .flatMap { Double($0.dropFirst("timeout=".count)) }
        return (id, timeout ?? 60)
    }

    /// The interleaved channel the camera sends the picture on.
    var videoChannel: UInt8? {
        guard let transport = headers["transport"] else { return nil }
        for part in transport.split(separator: ";") where part.lowercased().hasPrefix("interleaved=") {
            let channels = part.dropFirst("interleaved=".count).split(separator: "-")
            return channels.first.flatMap { UInt8($0) }
        }
        return nil
    }
}

/// The picture a camera describes: its control address, its codec, and the
/// decoder setup when the description carries it.
struct CameraVideoTrack: Equatable {
    var control: String
    var codec: String
    var parameterSets: [Data]

    /// The first video track in an SDP description.
    init?(sdp: String, base: String) {
        var inVideo = false
        var control: String?
        var codec: String?
        var sets: [Data] = []
        for raw in sdp.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("m=") {
                if inVideo { break }
                inVideo = line.hasPrefix("m=video")
                continue
            }
            guard inVideo else { continue }
            if line.hasPrefix("a=control:") {
                control = String(line.dropFirst("a=control:".count))
            } else if line.hasPrefix("a=rtpmap:") {
                codec = line.split(separator: " ").dropFirst().first?
                    .split(separator: "/").first.map { $0.uppercased() }
            } else if line.hasPrefix("a=fmtp:"), let range = line.range(of: "sprop-parameter-sets=") {
                let value = line[range.upperBound...].prefix { $0 != ";" }
                sets = value.split(separator: ",").compactMap {
                    Data(base64Encoded: $0.trimmingCharacters(in: .whitespaces))
                }
            }
        }
        guard inVideo, let codec else { return nil }
        self.codec = codec
        parameterSets = sets
        guard let control, control != "*" else {
            self.control = base
            return
        }
        self.control = control.lowercased().hasPrefix("rtsp://")
            ? control : (base.hasSuffix("/") ? base : base + "/") + control
    }
}
