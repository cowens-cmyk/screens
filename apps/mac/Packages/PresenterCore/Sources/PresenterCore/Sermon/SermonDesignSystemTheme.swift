import Foundation

/// A sermon series built from a design system's files (Hope's "Sermon
/// Slides Design System": a background for each slide type, a lower-third
/// bar for each, the series fonts and colors) rather than from one piece of
/// artwork. Words are text on the series background, so changing slides
/// fades only the words, and the reference sits in the same place on
/// every slide.
///
/// Each message design comes three ways: the room's (LED wall), the
/// livestream's lower third, and the side TVs' (the same words much larger
/// and centered).
public struct SermonDesignFiles: Sendable, Equatable {
    public var name: String
    /// Full-screen backgrounds (media ids), no words in them.
    public var scriptureBackground: String?
    public var pointBackground: String?
    public var pointScriptureBackground: String?
    /// Transparent 1920×1080 lower-third bars (media ids).
    public var scriptureBar: String?
    public var pointBar: String?
    public var pointScriptureBar: String?
    public var headingFont: String
    public var bodyFont: String
    public var boldFont: String
    public var textColor: String
    public var accentColor: String

    public init(
        name: String,
        scriptureBackground: String? = nil, pointBackground: String? = nil, pointScriptureBackground: String? = nil,
        scriptureBar: String? = nil, pointBar: String? = nil, pointScriptureBar: String? = nil,
        headingFont: String = "GothamBlack", bodyFont: String = "Gotham-Book", boldFont: String = "GothamBold",
        textColor: String = "#F7F4EDFF", accentColor: String = "#C99D58FF"
    ) {
        self.name = name
        self.scriptureBackground = scriptureBackground
        self.pointBackground = pointBackground
        self.pointScriptureBackground = pointScriptureBackground
        self.scriptureBar = scriptureBar
        self.pointBar = pointBar
        self.pointScriptureBar = pointScriptureBar
        self.headingFont = headingFont
        self.bodyFont = bodyFont
        self.boldFont = boldFont
        self.textColor = textColor
        self.accentColor = accentColor
    }
}

public enum SermonDesignSystemTheme {
    /// The small line over a point ("POINT 1"); a slide without one shows none.
    public static let labelText = "Label"

    public static func make(_ files: SermonDesignFiles, id: String = UUID().uuidString) -> Theme {
        let accent = files.accentColor, ink = files.textColor
        typealias Box = (x: Double, y: Double, w: Double, h: Double)

        func art(_ mediaID: String?, name: String = "Series Art") -> [SlideObject] {
            guard let mediaID else {
                return [SlideObject(
                    id: UUID().uuidString, objectKind: .shape, name: "Background", text: "",
                    x: 0, y: 0, width: 1920, height: 1080, shapeKind: .rectangle,
                    fill: ObjectFill(fillKind: .solid, colorHex: "#0E1B2AFF"))]
            }
            return [SlideObject(
                id: UUID().uuidString, objectKind: .shape, name: name, text: "",
                x: 0, y: 0, width: 1920, height: 1080, shapeKind: .rectangle,
                fill: ObjectFill(fillKind: .media, mediaId: mediaID, mediaScaleMode: .fill))]
        }
        func rule(x: Double, y: Double) -> SlideObject {
            SlideObject(
                id: UUID().uuidString, objectKind: .shape, name: "Rule", text: "",
                x: x, y: y, width: 56, height: 2, shapeKind: .rectangle,
                fill: ObjectFill(fillKind: .solid, colorHex: accent))
        }
        func text(
            _ name: String, _ sample: String, _ box: Box, size: Double, font: String, color: String,
            align: TextHorizontalAlignment = .center, vertical: TextVerticalAlignment = .top,
            caps: Bool = false, tracking: Double? = nil, lineHeight: Double? = nil, minScale: Double = 0.6
        ) -> SlideObject {
            SlideObject(
                id: UUID().uuidString, objectKind: .text, name: name, text: sample,
                x: box.x, y: box.y, width: box.w, height: box.h,
                textStyle: TextStyle(
                    fontName: font, fontSize: size, colorHex: color, tracking: tracking,
                    lineHeightMultiple: lineHeight, horizontalAlignment: align, verticalAlignment: vertical,
                    textTransform: caps ? .uppercase : nil, autoShrink: true, minFontSize: (size * minScale).rounded(),
                    balancedWrap: true))
        }
        // The reference: gold, bold, open letter spacing, in capitals.
        func reference(_ box: Box, size: Double, align: TextHorizontalAlignment = .center) -> SlideObject {
            text("Reference", "John 3:16 ESV", box, size: size, font: files.boldFont, color: accent,
                 align: align, vertical: .middle, caps: true, tracking: size * 0.28, minScale: 0.7)
        }
        func label(_ box: Box, size: Double, align: TextHorizontalAlignment = .center) -> SlideObject {
            text(labelText, "Point 1", box, size: size, font: files.boldFont, color: accent,
                 align: align, vertical: .middle, caps: true, tracking: size * 0.28, minScale: 0.7)
        }
        func verse(_ box: Box, size: Double, align: TextHorizontalAlignment = .center, minScale: Double = 0.6) -> SlideObject {
            text("Verse", "For God so loved the world…", box, size: size, font: files.bodyFont, color: ink,
                 align: align, lineHeight: 1.15, minScale: minScale)
        }
        func point(_ box: Box, size: Double, align: TextHorizontalAlignment = .center,
                   vertical: TextVerticalAlignment = .top) -> SlideObject {
            text("Point", "Main point goes here", box, size: size, font: files.headingFont, color: ink,
                 align: align, vertical: vertical, caps: true, tracking: size * 0.02)
        }
        func design(_ name: String, folder: String? = nil, _ objects: [SlideObject]) -> Slide {
            Slide(id: UUID().uuidString, name: name, objects: objects, folder: folder)
        }
        let thirds = BasicTemplates.lowerThirds, tvs = SermonSideTVs.folder
        let S = SermonSeriesTheme.self

        // The room (LED wall).
        let scripture = design(S.scriptureCategory, art(files.scriptureBackground) + [
            rule(x: 932, y: 134),
            reference((0, 78, 1920, 44), size: 26),
            verse((210, 170, 1500, 560), size: 54),
        ])
        let pointDesign = design(S.pointCategory, art(files.pointBackground) + [
            label((0, 150, 1920, 44), size: 26),
            point((160, 230, 1600, 300), size: 96),
        ])
        let pointScripture = design(S.pointScriptureCategory, art(files.pointScriptureBackground) + [
            rule(x: 860, y: 334),
            point((70, 280, 620, 560), size: 80),
            reference((860, 276, 980, 40), size: 24, align: .left),
            verse((860, 360, 980, 560), size: 42, align: .left),
        ])
        let title = design(S.titleCategory, art(files.pointBackground) + [
            text("Title", "Message Title", (160, 360, 1600, 240), size: 110, font: files.headingFont, color: ink,
                 vertical: .bottom, caps: true, tracking: 2),
            text("Subtitle", "Series Name", (160, 630, 1600, 60), size: 30, font: files.boldFont, color: accent,
                 vertical: .middle, caps: true, tracking: 8),
        ])

        // The livestream's lower thirds, on the series bars.
        let scriptureLower = design("\(S.scriptureCategory) (Lower Third)", folder: thirds, art(files.scriptureBar, name: "Bar") + [
            reference((260, 868, 1400, 38), size: 19),
            verse((260, 912, 1400, 140), size: 32, minScale: 0.65),
        ])
        let pointLower = design("\(S.pointCategory) (Lower Third)", folder: thirds, art(files.pointBar, name: "Bar") + [
            label((40, 880, 1238, 34), size: 19),
            point((40, 922, 1238, 76), size: 58, vertical: .middle),
        ])
        let pointScriptureLower = design("\(S.pointScriptureCategory) (Lower Third)", folder: thirds, art(files.pointScriptureBar, name: "Bar") + [
            point((30, 836, 930, 66), size: 36, align: .left, vertical: .middle),
            reference((60, 916, 1800, 32), size: 18, align: .left),
            verse((60, 952, 1800, 108), size: 28, align: .left, minScale: 0.65),
        ])

        // The side TVs: the same words much larger, centered.
        // The side TVs keep one background (the point one) on every slide,
        // so changing slides fades only the words.
        let tvBackground = files.pointBackground ?? files.scriptureBackground
        let scriptureTV = design(S.scriptureCategory + SermonSideTVs.suffix, folder: tvs, art(tvBackground) + [
            rule(x: 932, y: 222),
            reference((0, 150, 1920, 58), size: 34),
            verse((110, 270, 1700, 560), size: 76, minScale: 0.6),
        ])
        let pointTV = design(S.pointCategory + SermonSideTVs.suffix, folder: tvs, art(tvBackground) + [
            label((0, 290, 1920, 58), size: 36),
            point((160, 390, 1600, 440), size: 150),
        ])
        let pointScriptureTV = design(S.pointScriptureCategory + SermonSideTVs.suffix, folder: tvs, art(tvBackground) + [
            rule(x: 932, y: 450),
            point((120, 120, 1680, 240), size: 100, vertical: .bottom),
            reference((0, 386, 1920, 52), size: 30),
            verse((140, 480, 1640, 480), size: 62, minScale: 0.6),
        ])
        let titleTV = design(S.titleCategory + SermonSideTVs.suffix, folder: tvs, art(tvBackground) + [
            text("Title", "Message Title", (120, 260, 1680, 420), size: 160, font: files.headingFont, color: ink,
                 vertical: .bottom, caps: true, tracking: 3),
            text("Subtitle", "Series Name", (120, 720, 1680, 80), size: 42, font: files.boldFont, color: accent,
                 vertical: .middle, caps: true, tracking: 10),
        ])

        // Songs in the series' look, as every series has.
        let worship = S.worshipDesign(from: pointDesign)
        let worshipLower = S.worshipLowerThird(from: pointLower)
        let ties = [(S.pointCategory, pointLower), (S.scriptureCategory, scriptureLower),
                    (S.pointScriptureCategory, pointScriptureLower), (S.worshipCategory, worshipLower)]
        return Theme(
            id: id, name: files.name, fontFamily: files.bodyFont, fontSize: 72, textColorHex: ink,
            backgroundColorHex: "#0E1B2AFF",
            // Point stays first: it's the design a slide with no category falls back to.
            slides: [pointDesign, scripture, pointScripture, title, worship,
                     pointLower, scriptureLower, pointScriptureLower, worshipLower,
                     pointTV, scriptureTV, pointScriptureTV, titleTV],
            streamDesigns: [S.titleRoute]
                + ties.map { StreamDesign(category: $0.0, mode: .design, themeId: id, slideId: $0.1.id) },
            isSermonSeries: true)
    }
}
