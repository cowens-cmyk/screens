import Foundation

/// A series design's version for the side TVs: the same words, much larger
/// and centered, on the same background, for TVs beside the LED wall. A
/// series theme keeps one per message design ("Bible (Side TVs)" in the
/// Side TVs folder); while a slide on that design is live the side TVs
/// draw it with this one, as the livestream draws its lower third.
public enum SermonSideTVs {
    public static let folder = "Side TVs"
    public static let suffix = " (Side TVs)"

    /// The message designs that get a side TVs version.
    public static let categories = [
        SermonSeriesTheme.pointCategory, SermonSeriesTheme.scriptureCategory,
        SermonSeriesTheme.pointScriptureCategory, SermonSeriesTheme.titleCategory,
    ]

    public static func isSideTVs(_ slide: Slide) -> Bool {
        (slide.folder ?? "").caseInsensitiveCompare(folder) == .orderedSame
    }

    /// The side TVs version of `category` in `theme`, if it has one.
    public static func design(for category: String, in theme: Theme) -> Slide? {
        let wanted = (category + suffix).lowercased()
        return (theme.slides ?? []).first { isSideTVs($0) && $0.name.lowercased() == wanted }
    }

    /// `theme` cut down to the side TVs version of `category`, answering to
    /// the category's name, for drawing the live slide on the side TVs.
    /// Nil when the theme has none for it.
    public static func scoped(_ theme: Theme, category: String) -> Theme? {
        guard var twin = design(for: category, in: theme) else { return nil }
        twin.name = category
        twin.folder = nil
        var scoped = theme
        scoped.slides = [twin]
        return scoped
    }

    /// The side TVs keep one background through a whole message: every
    /// side TVs design gets the Point one's full-screen picture, so going
    /// from a point to a scripture changes only the words, never the art
    /// behind them (a series' room designs may each have their own). Nil
    /// when they already share it.
    public static func sharingOneBackground(_ slides: [Slide]) -> [Slide]? {
        func backgroundIndex(_ design: Slide) -> Int? {
            design.objects.firstIndex { object in
                object.fill?.fillKind == .media && (object.width ?? 0) >= 1900 && (object.height ?? 0) >= 1060
                    && abs(object.x ?? 0) < 10 && abs(object.y ?? 0) < 10
            }
        }
        let wanted = (SermonSeriesTheme.pointCategory + suffix).lowercased()
        guard let point = slides.first(where: { isSideTVs($0) && $0.name.lowercased() == wanted }),
              let index = backgroundIndex(point), let shared = point.objects[index].fill?.mediaId
        else { return nil }
        var changed = false
        let result = slides.map { design -> Slide in
            guard isSideTVs(design), let at = backgroundIndex(design),
                  design.objects[at].fill?.mediaId != shared else { return design }
            var design = design
            design.objects[at].fill?.mediaId = shared
            changed = true
            return design
        }
        return changed ? result : nil
    }

    /// A side TVs version made from a room design: its art and shapes as
    /// they are, its text larger and centered across the TV's safe width.
    /// For series made before side TVs versions existed.
    public static func derived(from design: Slide) -> Slide {
        var twin = design
        twin.id = UUID().uuidString
        twin.name = design.name + suffix
        twin.folder = folder
        twin.animationOrder = nil
        twin.history = nil
        twin.objects = design.objects.map { object in
            var copy = object
            copy.id = UUID().uuidString
            guard object.objectKind == .text else { return copy }
            let size = (object.textStyle?.fontSize ?? 60) * 1.4
            var style = object.textStyle ?? TextStyle()
            style.fontSize = size.rounded()
            style.minFontSize = ((style.minFontSize ?? size * 0.5) * 1.2).rounded()
            style.autoShrink = true
            style.horizontalAlignment = .center
            copy.textStyle = style
            copy.x = 96
            copy.width = 1728
            if let y = object.y, let h = object.height {
                let grown = min(h * 1.3, 1080 - 54 - y)
                copy.height = max(h, grown)
            }
            return copy
        }
        return twin
    }

    /// `theme`'s message designs that have no side TVs version yet, made
    /// from the room design. Nil when there's nothing to add.
    public static func missing(in theme: Theme) -> [Slide]? {
        let slides = theme.slides ?? []
        let made = categories.compactMap { category -> Slide? in
            guard design(for: category, in: theme) == nil,
                  let room = slides.first(where: {
                      !isSideTVs($0) && !SermonSeriesTheme.isLowerThird($0)
                          && $0.name.caseInsensitiveCompare(category) == .orderedSame
                  })
            else { return nil }
            return derived(from: room)
        }
        return made.isEmpty ? nil : made
    }
}
