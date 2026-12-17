import Darwin
import Foundation

/// A plain connection to a camera. Every wait has an end, so a camera that
/// is off, or stops answering, never holds anything up for long.
final class CameraSocket {
    enum Failure: Error, Equatable {
        case unreachable
        case timedOut
        case closed
    }

    private let descriptor: Int32
    private var buffer: [UInt8] = []
    private var start = 0

    init(host: String, port: UInt16, timeout: Double) throws {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var found: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &found) == 0, let info = found else {
            throw Failure.unreachable
        }
        defer { freeaddrinfo(info) }
        let descriptor = socket(info.pointee.ai_family, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw Failure.unreachable }
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(descriptor, IPPROTO_TCP, TCP_NODELAY, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
        if connect(descriptor, info.pointee.ai_addr, info.pointee.ai_addrlen) != 0 {
            guard errno == EINPROGRESS, Self.wait(descriptor, for: Int16(POLLOUT), seconds: timeout) else {
                close(descriptor)
                throw Failure.unreachable
            }
            var problem: Int32 = 0
            var size = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &problem, &size)
            guard problem == 0 else {
                close(descriptor)
                throw Failure.unreachable
            }
        }
        self.descriptor = descriptor
    }

    deinit { close(descriptor) }

    private static func wait(_ descriptor: Int32, for events: Int16, seconds: Double) -> Bool {
        var entry = pollfd(fd: descriptor, events: events, revents: 0)
        return poll(&entry, 1, Int32(max(seconds, 0) * 1000)) > 0
    }

    func send(_ data: Data, timeout: Double = 2) throws {
        var rest = [UInt8](data)[...]
        while !rest.isEmpty {
            let sent = rest.withUnsafeBytes { Darwin.send(descriptor, $0.baseAddress, $0.count, 0) }
            if sent > 0 {
                rest = rest.dropFirst(sent)
            } else if errno == EAGAIN {
                guard Self.wait(descriptor, for: Int16(POLLOUT), seconds: timeout) else { throw Failure.timedOut }
            } else if errno != EINTR {
                throw Failure.closed
            }
        }
    }

    private var waiting: Int { buffer.count - start }

    private func fill(timeout: Double) throws {
        if start > 0, start == buffer.count || start > 1 << 20 {
            buffer.removeFirst(start)
            start = 0
        }
        guard Self.wait(descriptor, for: Int16(POLLIN), seconds: timeout) else { throw Failure.timedOut }
        let got = withUnsafeTemporaryAllocation(byteCount: 1 << 16, alignment: 1) { chunk -> Int in
            let count = recv(descriptor, chunk.baseAddress, chunk.count, 0)
            if count > 0 { buffer.append(contentsOf: chunk[0..<count]) }
            return count
        }
        if got == 0 { throw Failure.closed }
        if got < 0, errno != EAGAIN, errno != EINTR { throw Failure.closed }
    }

    func read(_ count: Int, timeout: Double) throws -> Data {
        while waiting < count { try fill(timeout: timeout) }
        defer { start += count }
        return Data(buffer[start..<(start + count)])
    }

    /// The next byte, left in place.
    func peek(timeout: Double) throws -> UInt8 {
        while waiting < 1 { try fill(timeout: timeout) }
        return buffer[start]
    }

    /// Up to and including `end`.
    func read(through end: [UInt8], limit: Int = 1 << 16, timeout: Double) throws -> Data {
        var from = start
        while true {
            var at = from
            while at + end.count <= buffer.count {
                if buffer[at..<(at + end.count)].elementsEqual(end) { return try read(at + end.count - start, timeout: timeout) }
                at += 1
            }
            guard waiting < limit else { throw Failure.closed }
            let scanned = at - start
            try fill(timeout: timeout)
            from = start + scanned
        }
    }
}
