import Foundation

/// The everyday Hope Church message theme, for a standalone message or a
/// week without its own series. It follows the Hope Church Design System:
/// the brand blues (navy into bright) with the icon mark as a quiet
/// watermark and the logo top-left, Gotham Black headings in capitals,
/// small tracked sky-blue eyebrows (a point's label, a verse's reference),
/// words on the left like the brand's slides, and the bottom of the room's
/// slides left clear.
///
/// Like every sermon series, each design comes three ways: the room's (LED
/// wall), the livestream's lower third, and the side TVs' (the same words
/// much larger and centered, on the background without the logo).
public enum HopeChurchTheme {
    public static let name = "Hope Church"

    /// The art, as media ids once imported.
    public struct Art: Sendable, Equatable {
        public var wallBackground: String?
        public var sideTVBackground: String?
        public var scriptureBar: String?
        public var pointBar: String?
        public init(wallBackground: String? = nil, sideTVBackground: String? = nil,
                    scriptureBar: String? = nil, pointBar: String? = nil) {
            self.wallBackground = wallBackground
            self.sideTVBackground = sideTVBackground
            self.scriptureBar = scriptureBar
            self.pointBar = pointBar
        }
    }

    /// The art's file names, in the order of `Art`'s fields. A new look
    /// gets new names, so a theme made with older art can tell (`art(in:)`
    /// against these) and take the new art in place.
    public static let artFiles = [
        "Hope-Wall-Background-2.jpg", "Hope-Side-TV-Background-2.jpg",
        "Hope-Scripture-Lower-Third-2.png", "Hope-Point-Lower-Third-2.png",
    ]

    /// Whether a media name is one of the current art files (with or
    /// without its extension).
    public static func isCurrentArt(_ mediaName: String) -> Bool {
        artFiles.contains { $0 == mediaName || ($0 as NSString).deletingPathExtension == mediaName }
    }

    /// The art a Hope Church theme draws: the room's and side TVs'
    /// backgrounds and the two lower-third bars, read from its designs.
    public static func art(in theme: Theme) -> Art {
        let slides = theme.slides ?? []
        func media(_ design: Slide?) -> String? {
            design?.objects.first { $0.fill?.fillKind == .media }?.fill?.mediaId
        }
        let S = SermonSeriesTheme.self
        return Art(
            wallBackground: media(slides.first { $0.name == S.pointCategory && $0.folder == nil }),
            sideTVBackground: media(SermonSideTVs.design(for: S.pointCategory, in: theme)),
            scriptureBar: media(slides.first { $0.name == "\(S.scriptureCategory) (Lower Third)" }),
            pointBar: media(slides.first { $0.name == "\(S.pointCategory) (Lower Third)" }))
    }

    /// The theme with its art swapped for new art, everything else (its id,
    /// its designs, any edits to them) kept.
    public static func replacingArt(in theme: Theme, with art: Art) -> Theme {
        let old = self.art(in: theme)
        var swap: [String: String] = [:]
        for (from, to) in [(old.wallBackground, art.wallBackground), (old.sideTVBackground, art.sideTVBackground),
                           (old.scriptureBar, art.scriptureBar), (old.pointBar, art.pointBar)] {
            if let from, let to { swap[from] = to }
        }
        var result = theme
        result.slides = theme.slides?.map { slide in
            var slide = slide
            slide.objects = slide.objects.map { object in
                var object = object
                if let id = object.fill?.mediaId, let to = swap[id] { object.fill?.mediaId = to }
                return object
            }
            return slide
        }
        return result
    }

    // The brand: white words, sky eyebrows, Gotham.
    static let white = "#FFFFFFFF"
    static let sky = "#6BC4E8FF"
    static let navy = "#004A98FF"
    static let heading = "GothamBlack"
    static let bold = "GothamBold"
    static let body = "Gotham-Book"

    /// A Hope Church theme: what `isHope` recognizes.
    public static func isHope(_ theme: Theme) -> Bool {
        theme.isSermonSeries == true && theme.name == name
    }

    public static func make(_ art: Art, id: String = UUID().uuidString) -> Theme {
        typealias Box = (x: Double, y: Double, w: Double, h: Double)

        func background(_ mediaID: String?, name: String = "Background") -> [SlideObject] {
            [SlideObject(
                id: UUID().uuidString, objectKind: .shape, name: name, text: "",
                x: 0, y: 0, width: 1920, height: 1080, shapeKind: .rectangle,
                fill: mediaID.map { ObjectFill(fillKind: .media, mediaId: $0, mediaScaleMode: .fill) }
                    ?? ObjectFill(fillKind: .solid, colorHex: navy))]
        }
        func bar(_ mediaID: String?) -> [SlideObject] {
            guard let mediaID else { return [] }
            return [SlideObject(
                id: UUID().uuidString, objectKind: .shape, name: "Bar", text: "",
                x: 0, y: 0, width: 1920, height: 1080, shapeKind: .rectangle,
                fill: ObjectFill(fillKind: .media, mediaId: mediaID, mediaScaleMode: .fill))]
        }
        // The brand's short sky rule under an eyebrow.
        func rule(x: Double, y: Double, width: Double = 72) -> SlideObject {
            SlideObject(
                id: UUID().uuidString, objectKind: .shape, name: "Rule", text: "",
                x: x, y: y, width: width, height: 4, shapeKind: .rectangle,
                fill: ObjectFill(fillKind: .solid, colorHex: sky))
        }
        func text(
            _ name: String, _ sample: String, _ box: Box, size: Double, font: String, color: String,
            align: TextHorizontalAlignment, vertical: TextVerticalAlignment = .top,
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
        // The eyebrow: bold, sky, capitals, letters spread (0.3em).
        func eyebrow(_ name: String, _ sample: String, _ box: Box, size: Double, align: TextHorizontalAlignment) -> SlideObject {
            text(name, sample, box, size: size, font: bold, color: sky, align: align, vertical: .middle,
                 caps: true, tracking: size * 0.3, minScale: 0.7)
        }
        func reference(_ box: Box, size: Double, align: TextHorizontalAlignment = .left) -> SlideObject {
            eyebrow("Reference", "John 3:16 ESV", box, size: size, align: align)
        }
        func label(_ box: Box, size: Double, align: TextHorizontalAlignment = .left) -> SlideObject {
            eyebrow(SermonDesignSystemTheme.labelText, "Point 1", box, size: size, align: align)
        }
        func verse(_ box: Box, size: Double, align: TextHorizontalAlignment = .left, minScale: Double = 0.6) -> SlideObject {
            text("Verse", "For God so loved the world…", box, size: size, font: body, color: white,
                 align: align, lineHeight: 1.18, minScale: minScale)
        }
        // Headings: Gotham Black, capitals, tight lines (the guide: 0.95–1.05).
        func point(_ box: Box, size: Double, align: TextHorizontalAlignment = .left,
                   vertical: TextVerticalAlignment = .top) -> SlideObject {
            text("Point", "Main point goes here", box, size: size, font: heading, color: white,
                 align: align, vertical: vertical, caps: true, lineHeight: 0.95)
        }
        func design(_ name: String, folder: String? = nil, _ objects: [SlideObject]) -> Slide {
            Slide(id: UUID().uuidString, name: name, objects: objects, folder: folder)
        }
        let thirds = BasicTemplates.lowerThirds, tvs = SermonSideTVs.folder
        let S = SermonSeriesTheme.self
        let wall = art.wallBackground, tv = art.sideTVBackground ?? art.wallBackground

        // The room (LED wall): words from the left margin, under the logo,
        // the bottom 15% left clear.
        let scripture = design(S.scriptureCategory, background(wall) + [
            reference((150, 300, 1400, 50), size: 34),
            rule(x: 152, y: 368),
            verse((150, 400, 1400, 510), size: 58),
        ])
        let pointDesign = design(S.pointCategory, background(wall) + [
            label((150, 330, 1400, 56), size: 38),
            point((146, 410, 1300, 500), size: 150),
        ])
        let pointScripture = design(S.pointScriptureCategory, background(wall) + [
            point((146, 250, 1500, 200), size: 96, vertical: .bottom),
            reference((150, 486, 1400, 46), size: 30),
            rule(x: 152, y: 548),
            verse((150, 576, 1450, 336), size: 46),
        ])
        let title = design(S.titleCategory, background(wall) + [
            eyebrow("Subtitle", "Hope Church", (150, 330, 1400, 60), size: 40, align: .left),
            text("Title", "Message Title", (146, 410, 1300, 500), size: 170, font: heading, color: white,
                 align: .left, caps: true, lineHeight: 0.95),
        ])

        // The livestream's lower thirds: a brand band across the bottom with
        // the icon at its left; the words beside it.
        let scriptureLower = design("\(S.scriptureCategory) (Lower Third)", folder: thirds, bar(art.scriptureBar) + [
            reference((230, 870, 1600, 34), size: 22),
            verse((230, 912, 1620, 148), size: 32, minScale: 0.65),
        ])
        let pointLower = design("\(S.pointCategory) (Lower Third)", folder: thirds, bar(art.pointBar) + [
            label((230, 920, 1600, 30), size: 20),
            point((228, 954, 1620, 96), size: 58, vertical: .middle),
        ])
        let pointScriptureLower = design("\(S.pointScriptureCategory) (Lower Third)", folder: thirds, bar(art.scriptureBar) + [
            point((228, 862, 1620, 50), size: 38, vertical: .middle),
            reference((230, 920, 1600, 30), size: 20),
            verse((230, 956, 1620, 104), size: 28, minScale: 0.65),
        ])

        // The side TVs: the same words much larger and centered.
        let scriptureTV = design(S.scriptureCategory + SermonSideTVs.suffix, folder: tvs, background(tv) + [
            reference((0, 150, 1920, 58), size: 40, align: .center),
            rule(x: 924, y: 226),
            verse((110, 270, 1700, 640), size: 80, align: .center),
        ])
        let pointTV = design(S.pointCategory + SermonSideTVs.suffix, folder: tvs, background(tv) + [
            label((0, 260, 1920, 64), size: 44, align: .center),
            point((110, 350, 1700, 560), size: 190, align: .center),
        ])
        let pointScriptureTV = design(S.pointScriptureCategory + SermonSideTVs.suffix, folder: tvs, background(tv) + [
            point((110, 90, 1700, 270), size: 120, align: .center, vertical: .bottom),
            reference((0, 390, 1920, 54), size: 36, align: .center),
            rule(x: 924, y: 460),
            verse((130, 490, 1660, 500), size: 64, align: .center),
        ])
        let titleTV = design(S.titleCategory + SermonSideTVs.suffix, folder: tvs, background(tv) + [
            text("Title", "Message Title", (110, 230, 1700, 480), size: 200, font: heading, color: white,
                 align: .center, vertical: .bottom, caps: true, lineHeight: 0.95),
            eyebrow("Subtitle", "Hope Church", (110, 740, 1700, 70), size: 48, align: .center),
        ])

        let worship = S.worshipDesign(from: pointDesign)
        let worshipLower = S.worshipLowerThird(from: pointLower)
        let ties = [(S.pointCategory, pointLower), (S.scriptureCategory, scriptureLower),
                    (S.pointScriptureCategory, pointScriptureLower), (S.worshipCategory, worshipLower)]
        return Theme(
            id: id, name: name, fontFamily: body, fontSize: 72, textColorHex: white,
            backgroundColorHex: navy,
            // Point stays first: it's the design a slide with no category falls back to.
            slides: [pointDesign, scripture, pointScripture, title, worship,
                     pointLower, scriptureLower, pointScriptureLower, worshipLower,
                     pointTV, scriptureTV, pointScriptureTV, titleTV],
            streamDesigns: [S.titleRoute]
                + ties.map { StreamDesign(category: $0.0, mode: .design, themeId: id, slideId: $0.1.id) },
            isSermonSeries: true)
    }
}
