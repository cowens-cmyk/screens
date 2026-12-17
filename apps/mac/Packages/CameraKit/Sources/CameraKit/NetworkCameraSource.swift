import CoreVideo
import Foundation
import QuartzCore
import os

/// A network camera's live picture, over RTSP. It keeps its connection from
/// the moment it's made, so a camera slide has its picture at once, and
/// reconnects by itself when the camera restarts or the cable comes out.
public final class NetworkCameraSource: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case connecting
        case receiving(width: Int, height: Int)
        case offline
        /// The camera asks for a name and password before it shows anything.
        case needsPassword
        /// It sends something other than H.264.
        case unsupported(codec: String)

        public var isReceiving: Bool {
            if case .receiving = self { return true }
            return false
        }
    }

    private struct Shared {
        var pacer: FramePacer<CVPixelBuffer>?
        var state = State.connecting
        var frames = 0
    }

    private enum Stop: Error {
        case refused(State)
    }

    public let address: CameraAddress
    private let shared = OSAllocatedUnfairLock(uncheckedState: Shared())
    private let running = OSAllocatedUnfairLock(initialState: true)
    private let onStateChanged: (@Sendable (State) -> Void)?

    /// With no picture for this long, the connection is made again and the
    /// last picture comes down: an old one isn't live.
    private static let quietSeconds = 3.0
    private static let retrySeconds = 2.0

    public init(address: CameraAddress, onStateChanged: (@Sendable (State) -> Void)? = nil) {
        self.address = address
        self.onStateChanged = onStateChanged
        let thread = Thread { [weak self] in
            while let self, self.running.withLock({ $0 }) { self.watch() }
        }
        thread.name = "screens.camera.\(address.host)"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    public func latestFrame() -> CVPixelBuffer? {
        let now = CACurrentMediaTime()
        return shared.withLockUnchecked { $0.pacer?.frame(at: now) }
    }
    public var state: State { shared.withLock { $0.state } }
    /// How many pictures have come, for measuring.
    public var frameCount: Int { shared.withLock { $0.frames } }

    public func stop() {
        running.withLock { $0 = false }
        shared.withLockUnchecked { $0.pacer = nil }
    }

    private func set(_ state: State) {
        let changed = shared.withLock { shared in
            defer { shared.state = state }
            return shared.state != state
        }
        if changed, running.withLock({ $0 }) { onStateChanged?(state) }
    }

    /// One connection, from its start to its end, then a pause.
    private func watch() {
        do {
            try stream()
        } catch Stop.refused(let state) {
            set(state)
        } catch {
            set(.offline)
        }
        shared.withLockUnchecked { $0.pacer = nil }
        let until = Date().addingTimeInterval(Self.retrySeconds)
        while running.withLock({ $0 }), Date() < until { Thread.sleep(forTimeInterval: 0.1) }
    }

    private func stream() throws {
        let socket = try CameraSocket(host: address.host, port: address.port, timeout: 3)
        var sequence = 0

        func send(_ method: String, _ url: String, _ headers: [String] = []) throws {
            sequence += 1
            let lines = ["\(method) \(url) RTSP/1.0", "CSeq: \(sequence)", "User-Agent: Screens"] + headers
            try socket.send(Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8))
        }
        func answer() throws -> RTSPResponse {
            let head = try socket.read(through: Array("\r\n\r\n".utf8), timeout: Self.quietSeconds)
            let text = String(decoding: head.dropLast(4), as: UTF8.self)
            let length = RTSPResponse.headers(text.components(separatedBy: "\r\n"))["content-length"].flatMap { Int($0) } ?? 0
            guard (0...(1 << 20)).contains(length),
                  let response = RTSPResponse(head: text, body: try socket.read(length, timeout: Self.quietSeconds))
            else { throw CameraSocket.Failure.closed }
            return response
        }
        func ask(_ method: String, _ url: String, _ headers: [String] = []) throws -> RTSPResponse {
            try send(method, url, headers)
            let response = try answer()
            if response.status == 401 { throw Stop.refused(.needsPassword) }
            guard response.status == 200 else { throw Stop.refused(.offline) }
            return response
        }

        let described = try ask("DESCRIBE", address.url, ["Accept: application/sdp"])
        let base = described.headers["content-base"] ?? address.url
        guard let track = CameraVideoTrack(sdp: String(decoding: described.body, as: UTF8.self), base: base) else {
            throw Stop.refused(.unsupported(codec: "no video"))
        }
        guard track.codec == "H264" else { throw Stop.refused(.unsupported(codec: track.codec)) }
        let setup = try ask("SETUP", track.control, ["Transport: RTP/AVP/TCP;unicast;interleaved=0-1"])
        guard let session = setup.session else { throw CameraSocket.Failure.closed }
        let channel = setup.videoChannel ?? 0
        let sessionHeader = "Session: \(session.id)"
        try send("PLAY", address.url, [sessionHeader, "Range: npt=0.000-"])
        defer { try? send("TEARDOWN", address.url, [sessionHeader]) }

        var assembler = H264Assembler(parameterSets: track.parameterSets)
        let decoder = H264Decoder()
        let wordEvery = min(max(session.timeout / 2, 5), 25)
        var nextWord = Date().addingTimeInterval(wordEvery)
        var lastPicture = Date()

        while running.withLock({ $0 }) {
            if try socket.peek(timeout: Self.quietSeconds) == UInt8(ascii: "$") {
                let head = [UInt8](try socket.read(4, timeout: Self.quietSeconds))
                let packet = try socket.read(Int(head[2]) << 8 | Int(head[3]), timeout: Self.quietSeconds)
                if head[1] == channel {
                    for picture in assembler.take(packet) {
                        guard let sps = assembler.sps, let pps = assembler.pps,
                              let frame = autoreleasepool(invoking: { decoder.decode(picture, sps: sps, pps: pps) })
                        else { continue }
                        lastPicture = Date()
                        guard running.withLock({ $0 }) else { return }
                        shared.withLockUnchecked {
                            if $0.pacer == nil { $0.pacer = FramePacer() }
                            $0.pacer?.add(frame, stamp: picture.timestamp, at: CACurrentMediaTime())
                            $0.frames += 1
                        }
                        set(.receiving(width: CVPixelBufferGetWidth(frame), height: CVPixelBufferGetHeight(frame)))
                    }
                }
            } else {
                let response = try answer()
                if response.status == 401 { throw Stop.refused(.needsPassword) }
                // The session is gone (the camera restarted its stream).
                if response.status == 454 { throw CameraSocket.Failure.closed }
            }
            let now = Date()
            if now.timeIntervalSince(lastPicture) > Self.quietSeconds * 2 { throw CameraSocket.Failure.timedOut }
            if now >= nextWord {
                nextWord = now.addingTimeInterval(wordEvery)
                try send("GET_PARAMETER", address.url, [sessionHeader])
            }
        }
    }
}
