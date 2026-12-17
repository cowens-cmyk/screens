import Foundation

/// Where a network camera is: what the operator types (10.1.2.40) and the
/// addresses its picture and its controls answer on.
public struct CameraAddress: Equatable, Sendable {
    public let host: String
    public let port: UInt16
    /// The stream's path. PTZOptics cameras send their full picture on /1
    /// and a small one on /2.
    public let path: String

    public static let rtspPort: UInt16 = 554

    /// Takes a bare address, one with a port, or a whole rtsp:// link. Nil
    /// when it isn't one.
    public init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        let link = trimmed.contains("://") ? trimmed : "rtsp://" + trimmed
        guard let parts = URLComponents(string: link), parts.scheme?.lowercased() == "rtsp",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              Self.isHost(host)
        else { return nil }
        if let port = parts.port, !(1...65535).contains(port) { return nil }
        self.host = host
        port = parts.port.map(UInt16.init) ?? Self.rtspPort
        let query = parts.percentEncodedQuery.map { "?" + $0 } ?? ""
        let path = parts.percentEncodedPath
        self.path = (path.isEmpty || path == "/" ? "/1" : path) + query
    }

    /// A name, or four numbers that make an address. "10.1.2" and
    /// "10.1.2.400" are mistypes, not names.
    private static func isHost(_ host: String) -> Bool {
        guard host.allSatisfy({ $0.isNumber || $0 == "." }) else { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
    }

    public var url: String { "rtsp://\(host):\(port)\(path)" }

    /// What the operator sees and edits: just the address when the rest is
    /// as it normally is.
    public var text: String {
        port == Self.rtspPort && path == "/1" ? host : url
    }
}
