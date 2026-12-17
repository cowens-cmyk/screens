import Foundation

/// Moving a PTZ camera to one of its saved positions, over VISCA: the
/// control language PTZOptics and most PTZ cameras answer.
public enum CameraPreset {
    /// The presets VISCA can name.
    public static let range = 0...254
    public static let port: UInt16 = 5678

    public enum Outcome: Equatable, Sendable {
        /// It's there, and how long that took.
        case arrived(seconds: Double)
        /// It took the move but was still moving at the time limit.
        case stillMoving
        /// Nothing answered, or it turned the move down.
        case unreachable
    }

    static func recall(_ preset: Int) -> Data {
        Data([0x81, 0x01, 0x04, 0x3F, 0x02, UInt8(clamping: preset), 0xFF])
    }
    static let askPanTilt = Data([0x81, 0x09, 0x06, 0x12, 0xFF])
    static let askZoom = Data([0x81, 0x09, 0x04, 0x47, 0xFF])

    struct Position: Equatable {
        var pan: Int
        var tilt: Int
        var zoom: Int

        /// The camera's last digit can flicker while it stands still.
        func isSame(as other: Position) -> Bool {
            abs(pan - other.pan) <= 1 && abs(tilt - other.tilt) <= 1 && abs(zoom - other.zoom) <= 2
        }
    }

    /// The numbers in an answer: 90 50, then four half-bytes for each.
    static func numbers(in answer: Data, count: Int) -> [Int]? {
        let bytes = [UInt8](answer)
        guard bytes.count == 3 + count * 4, bytes[0] & 0xF0 == 0x90, bytes[1] & 0xF0 == 0x50, bytes.last == 0xFF
        else { return nil }
        return (0..<count).map { index in
            let digits = bytes[(2 + index * 4)..<(6 + index * 4)]
            return Int(Int16(bitPattern: digits.reduce(UInt16(0)) { $0 << 4 | UInt16($1 & 0x0F) }))
        }
    }

    /// Tells when a camera has come to rest after being sent somewhere. One
    /// that never moves is already there, so it's given a moment to start.
    struct Settling {
        static let startSeconds = 0.6
        static let restSeconds = 0.25
        private let start: Position?
        private var last: Position?
        private var restingSince: Double?
        private var moved = false

        init(start: Position?) { self.start = start }

        /// `at` is seconds since it was sent.
        mutating func take(_ position: Position, at: Double) -> Bool {
            if let start, !position.isSame(as: start) { moved = true }
            if let last, position.isSame(as: last) {
                restingSince = restingSince ?? at
            } else {
                restingSince = at
            }
            last = position
            guard let restingSince, at - restingSince >= Self.restSeconds else { return false }
            return moved || at >= Self.startSeconds
        }
    }

    /// Sends the camera to a preset and waits until it has arrived, so the
    /// move itself isn't seen. Never longer than `limit`.
    public static func go(to preset: Int, host: String, port: UInt16 = port, limit: Double = 8) async -> Outcome {
        let cancelled = CancelFlag()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                DispatchQueue.global(qos: .userInitiated).async {
                    done.resume(returning: move(
                        to: preset, host: host, port: port, limit: limit, isCancelled: { cancelled.isSet }))
                }
            }
        } onCancel: {
            cancelled.set()
        }
    }

    private static func move(
        to preset: Int, host: String, port: UInt16, limit: Double, isCancelled: () -> Bool
    ) -> Outcome {
        guard range.contains(preset),
              let socket = try? CameraSocket(host: host, port: port, timeout: 1.5) else { return .unreachable }
        let before = position(socket)
        guard !isCancelled() else { return .stillMoving }
        let sent = Date()
        guard (try? socket.send(recall(preset))) != nil else { return .unreachable }
        var settling = Settling(start: before)
        var silent = 0
        while true {
            let elapsed = Date().timeIntervalSince(sent)
            if isCancelled() || elapsed >= limit { return .stillMoving }
            Thread.sleep(forTimeInterval: 0.05)
            guard let now = position(socket) else {
                silent += 1
                // It moved but won't say where it is: give it a usual move.
                if silent >= 3 {
                    Thread.sleep(forTimeInterval: max(0, min(limit, 3) - Date().timeIntervalSince(sent)))
                    return .stillMoving
                }
                continue
            }
            silent = 0
            let at = Date().timeIntervalSince(sent)
            if settling.take(now, at: at) { return .arrived(seconds: at) }
        }
    }

    private static func position(_ socket: CameraSocket) -> Position? {
        guard let place = ask(askPanTilt, count: 2, socket), let zoom = ask(askZoom, count: 1, socket) else { return nil }
        return Position(pan: place[0], tilt: place[1], zoom: zoom[0])
    }

    /// The answer to one question. The camera's word that it took or
    /// finished a move can come in between, and is passed over.
    private static func ask(_ question: Data, count: Int, _ socket: CameraSocket) -> [Int]? {
        guard (try? socket.send(question)) != nil else { return nil }
        for _ in 0..<4 {
            guard let answer = try? socket.read(through: [0xFF], limit: 64, timeout: 0.5) else { return nil }
            if let numbers = numbers(in: answer, count: count) { return numbers }
        }
        return nil
    }
}

private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
