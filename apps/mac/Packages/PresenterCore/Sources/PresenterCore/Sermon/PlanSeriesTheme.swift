import Foundation

/// Which series theme a Shepherd plan's message uses, worked out from the
/// plan's series (its name and the sermon graphic added on Shepherd) so a
/// new series needs nothing done in Screens:
///
/// - a series theme with the plan's series name is used;
/// - else, with a sermon graphic, one is built from it (named after the
///   series) and used;
/// - else the everyday Hope Church theme is used.
///
/// A series picked by hand is never changed: only a plan with no series yet,
/// or one on the Hope Church fallback, is set. So a graphic added later
/// still gets its series theme.
public enum PlanSeriesTheme {

    public enum Decision: Equatable, Sendable {
        case keep
        case use(String)
        case build(name: String, artURL: String)
    }

    /// Series names compared loosely: case, curly apostrophes, spacing.
    public static func key(_ name: String) -> String {
        name.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// - Parameters:
    ///   - current: the plan's series theme now ("" or nil for none).
    ///   - seriesThemes: the library's series themes, (id, name).
    ///   - hopeID: the Hope Church theme's id, when it's in the library.
    public static func decide(
        series: String?, artURL: String?, current: String?,
        seriesThemes: [(id: String, name: String)], hopeID: String?
    ) -> Decision {
        let current = current ?? ""
        guard current.isEmpty || current == hopeID else { return .keep }
        let name = (series ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            let wanted = key(name)
            if let match = seriesThemes.first(where: { key($0.name) == wanted && $0.id != hopeID }) {
                return match.id == current ? .keep : .use(match.id)
            }
            let art = (artURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !art.isEmpty { return .build(name: name, artURL: art) }
        }
        if let hopeID, current.isEmpty { return .use(hopeID) }
        return .keep
    }
}
