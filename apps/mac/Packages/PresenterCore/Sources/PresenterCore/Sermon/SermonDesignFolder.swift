import Foundation

/// What a series' design files folder holds, read from its file names: a
/// background and a lower-third bar for each slide type ("A-Scripture-
/// Background.jpg", "D-Scripture-Lower-Third.png", "bg-point.jpg"), and the
/// series fonts. Kept apart from the file system so it can be tested.
public enum SermonDesignFolder {

    public struct Picks: Equatable, Sendable {
        public var scriptureBackground: String?
        public var pointBackground: String?
        public var pointScriptureBackground: String?
        public var scriptureBar: String?
        public var pointBar: String?
        public var pointScriptureBar: String?

        /// Enough to build a series: at least one background.
        public var isUsable: Bool {
            scriptureBackground != nil || pointBackground != nil || pointScriptureBackground != nil
        }
    }

    static let pictures: Set<String> = ["jpg", "jpeg", "png", "heic", "tif", "tiff", "webp"]
    public static let fontExtensions: Set<String> = ["ttf", "otf", "ttc"]

    /// The file (path as given) for each slot. A name with both "point" and
    /// "scripture" is Point + Scripture; "lower" or "third" makes it a bar.
    public static func pick(_ paths: [String]) -> Picks {
        var picks = Picks()
        for path in paths.sorted() {
            let file = (path as NSString).lastPathComponent
            guard pictures.contains((file as NSString).pathExtension.lowercased()) else { continue }
            let name = file.lowercased().replacingOccurrences(of: "_", with: "-")
            let point = name.contains("point"), scripture = name.contains("scripture") || name.contains("verse") || name.contains("bible")
            let bar = name.contains("lower") || name.contains("third")
            func take(_ slot: WritableKeyPath<Picks, String?>) {
                if picks[keyPath: slot] == nil { picks[keyPath: slot] = path }
            }
            switch (point, scripture, bar) {
            case (true, true, false): take(\.pointScriptureBackground)
            case (true, true, true): take(\.pointScriptureBar)
            case (true, false, false): take(\.pointBackground)
            case (true, false, true): take(\.pointBar)
            case (false, true, false): take(\.scriptureBackground)
            case (false, true, true): take(\.scriptureBar)
            default: continue
            }
        }
        return picks
    }

    /// Whether a folder's file names look like design files rather than
    /// art or notes: a background for at least two slide types.
    public static func looksLikeDesignFiles(_ paths: [String]) -> Bool {
        let p = pick(paths)
        return [p.scriptureBackground, p.pointBackground, p.pointScriptureBackground].compactMap { $0 }.count >= 2
    }

    public struct Fonts: Equatable, Sendable {
        public var heading: String
        public var bold: String
        public var body: String
    }

    /// The heading (heaviest), bold and body faces among the folder's fonts,
    /// by PostScript name ("GothamBlack", "GothamBold", "Gotham-Book").
    public static func fonts(_ postScriptNames: [String]) -> Fonts? {
        guard !postScriptNames.isEmpty else { return nil }
        func first(_ words: [String]) -> String? {
            for word in words {
                if let hit = postScriptNames.first(where: { $0.lowercased().contains(word) && !$0.lowercased().contains("italic") }) {
                    return hit
                }
            }
            return nil
        }
        let heading = first(["black", "heavy", "ultra", "extrabold"]) ?? first(["bold"]) ?? postScriptNames[0]
        let bold = first(["bold", "semibold", "medium"]) ?? heading
        let body = first(["book", "regular", "roman", "text", "light"])
            ?? postScriptNames.first { $0 != heading && $0 != bold } ?? bold
        return Fonts(heading: heading, bold: bold, body: body)
    }

    /// Colors from a design system's CSS tokens ("--gold-500:#C99D58;
    /// --slide-reference:var(--gold-500)"): the accent (the reference or
    /// point color, else a gold or accent) and the text color (the verse
    /// color, else paper, off-white or text), as "#RRGGBBFF". Nil for one
    /// it can't find.
    public static func colors(css: String) -> (text: String?, accent: String?) {
        var values: [String: String] = [:]
        let pattern = try! NSRegularExpression(pattern: #"--([a-z0-9-]+)\s*:\s*([^;}\n]+)"#, options: .caseInsensitive)
        let ns = css as NSString
        for match in pattern.matches(in: css, range: NSRange(location: 0, length: ns.length)) {
            values[ns.substring(with: match.range(at: 1)).lowercased()] = ns.substring(with: match.range(at: 2))
                .trimmingCharacters(in: .whitespaces)
        }
        func hex(_ name: String, depth: Int = 0) -> String? {
            guard depth < 5, let value = values[name] else { return nil }
            if let range = value.range(of: #"#[0-9a-fA-F]{6}\b"#, options: .regularExpression) {
                return "#" + value[range].dropFirst().uppercased() + "FF"
            }
            if let range = value.range(of: #"var\(--([a-z0-9-]+)\)"#, options: [.regularExpression, .caseInsensitive]) {
                let inner = value[range].dropFirst(6).dropLast().lowercased()
                return hex(inner, depth: depth + 1)
            }
            return nil
        }
        func firstHex(_ names: [String]) -> String? { names.lazy.compactMap { hex($0) }.first }
        func named(_ words: [String], preferring mid: String = "500") -> String? {
            let keys = values.keys.sorted().filter { key in words.contains { key.contains($0) } && !key.contains("muted") }
            return firstHex(keys.filter { $0.contains(mid) }) ?? firstHex(keys)
        }
        let accent = firstHex(["slide-reference", "slide-point", "accent", "brand"]) ?? named(["gold", "accent"])
        let text = firstHex(["slide-verse", "slide-text", "text", "foreground"]) ?? named(["paper", "off-white", "cream", "ink"], preferring: "50")
        return (text, accent)
    }
}
