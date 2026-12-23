import Foundation

/// What a drag out of the media bin carries. One tile is its plain library
/// id, as it always was, so every place that takes a picture or video still
/// does. Several travel together as one piece of text: this prefix, then an
/// id on each line, in the order the bin shows them.
public enum MediaDrag {
    public static let prefix = "mxumedia::"

    /// The most tiles that go into a plan or onto slides at once. ⌘A can
    /// select thousands, and a plan with thousands of items added by mistake
    /// would hold up the whole app.
    public static let most = 100

    /// The text to drag for these ids; nil for none, or for too many.
    public static func payload(for ids: [String]) -> String? {
        let ids = unique(ids)
        guard ids.count > 1 else { return ids.first }
        guard ids.count <= most else { return nil }
        return prefix + ids.joined(separator: "\n")
    }

    /// Whether a drag carries several tiles.
    public static func isGroup(_ payload: String?) -> Bool {
        payload?.hasPrefix(prefix) ?? false
    }

    /// The ids in a drag of several tiles; nil for anything else, one tile's
    /// plain id included.
    public static func group(in payload: String) -> [String]? {
        guard payload.hasPrefix(prefix) else { return nil }
        let ids = unique(payload.dropFirst(prefix.count).split(separator: "\n").map(String.init))
        return ids.isEmpty ? nil : ids
    }

    /// The ids a drag carries, one tile or several. Other drags (a slide, a
    /// plan item) come back as they are, for the caller to turn away.
    public static func ids(in payload: String) -> [String] {
        group(in: payload) ?? (payload.isEmpty || payload.hasPrefix(prefix) ? [] : [payload])
    }

    private static func unique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
