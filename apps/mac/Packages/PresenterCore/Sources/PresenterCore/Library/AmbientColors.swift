import Foundation

/// The window's background lights take their colors from what's on the main
/// LED screen: one from its upper right, one from its lower left (where the
/// backdrop's two glows sit), each the region's most colorful average, then
/// calmed (darker, a little less saturated) so the slides still lead.
public struct AmbientRGB: Equatable, Sendable {
    public var r: Double, g: Double, b: Double

    public init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }
}

public enum AmbientColors {
    /// Darker than this overall, the screen counts as black: the default
    /// glows come back.
    static let blackBelow = 0.05

    /// Two glow colors from a small RGB image (row-major, 0...1); nil when
    /// the picture is essentially black.
    public static func pick(pixels: [AmbientRGB], width: Int, height: Int) -> (topRight: AmbientRGB, lowerLeft: AmbientRGB)? {
        guard width > 0, height > 0, pixels.count >= width * height else { return nil }
        let brightness = pixels.reduce(0) { $0 + max($1.r, $1.g, $1.b) } / Double(pixels.count)
        guard brightness >= blackBelow else { return nil }
        func region(_ xs: Range<Int>, _ ys: Range<Int>) -> AmbientRGB {
            var r = 0.0, g = 0.0, b = 0.0, total = 0.0
            for y in ys { for x in xs {
                let p = pixels[y * width + x]
                let high = max(p.r, p.g, p.b), low = min(p.r, p.g, p.b)
                let saturation = high > 0 ? (high - low) / high : 0
                // Colorful, lit pixels count most; grey and black barely.
                let weight = saturation * high + 0.02
                r += p.r * weight; g += p.g * weight; b += p.b * weight; total += weight
            } }
            return AmbientRGB(r: r / total, g: g / total, b: b / total)
        }
        let topRight = region((width / 3) ..< width, 0 ..< (height * 2 / 3))
        let lowerLeft = region(0 ..< (width * 2 / 3), (height / 3) ..< height)
        return (calm(topRight), calm(lowerLeft))
    }

    /// The backdrop's field: a few colors across, a few down.
    public static let fieldColumns = 4
    public static let fieldRows = 3
    /// The field's brightest a region can be, well under the glows' 0.6:
    /// it covers the whole window, so it stays a wash behind the slides.
    static let fieldPeak = 0.40

    /// The window backdrop as a heavily blurred copy of the main screen: one
    /// color for each of `columns` × `rows` regions (row-major, top row
    /// first), each region reaching half a region into its neighbors so the
    /// colors run into each other. A region's color is the hue of its most
    /// colorful pixels (so a picture's color still shows through white words
    /// over it) at the region's plain brightness (so a dark corner stays
    /// dark), then calmed. Nil when the picture is
    /// essentially black (the default backdrop comes back).
    public static func field(
        pixels: [AmbientRGB], width: Int, height: Int,
        columns: Int = fieldColumns, rows: Int = fieldRows
    ) -> [AmbientRGB]? {
        guard width > 0, height > 0, columns > 0, rows > 0, pixels.count >= width * height else { return nil }
        let brightness = pixels.prefix(width * height).reduce(0) { $0 + max($1.r, $1.g, $1.b) } / Double(width * height)
        guard brightness >= blackBelow else { return nil }
        let cellWidth = Double(width) / Double(columns), cellHeight = Double(height) / Double(rows)
        var colors: [AmbientRGB] = []
        colors.reserveCapacity(columns * rows)
        for row in 0 ..< rows {
            let ys = span(Double(row), cellHeight, limit: height)
            for column in 0 ..< columns {
                let xs = span(Double(column), cellWidth, limit: width)
                var plain = AmbientRGB(r: 0, g: 0, b: 0), vivid = AmbientRGB(r: 0, g: 0, b: 0)
                var count = 0.0, weights = 0.0
                for y in ys { for x in xs {
                    let p = pixels[y * width + x]
                    let high = max(p.r, p.g, p.b), low = min(p.r, p.g, p.b)
                    let saturation = high > 0 ? (high - low) / high : 0
                    let weight = saturation * high + 0.02
                    plain.r += p.r; plain.g += p.g; plain.b += p.b; count += 1
                    vivid.r += p.r * weight; vivid.g += p.g * weight; vivid.b += p.b * weight; weights += weight
                } }
                // The colorful average's hue at the plain average's brightness.
                let color = AmbientRGB(r: vivid.r / weights, g: vivid.g / weights, b: vivid.b / weights)
                let colorPeak = max(color.r, color.g, color.b)
                let plainPeak = max(plain.r, plain.g, plain.b) / count
                let scale = colorPeak > 0 ? plainPeak / colorPeak : 0
                colors.append(calmField(AmbientRGB(r: color.r * scale, g: color.g * scale, b: color.b * scale)))
            }
        }
        return colors
    }

    /// Region `index` of `size`, widened by half a region each side.
    private static func span(_ index: Double, _ size: Double, limit: Int) -> Range<Int> {
        let start = max(0, Int(((index - 0.5) * size).rounded(.down)))
        let end = min(limit, max(start + 1, Int(((index + 1.5) * size).rounded(.up))))
        return start ..< end
    }

    /// A field color: a little more saturated, its brightness eased under
    /// `fieldPeak`. Dark stays dark, so a dark corner of the screen is a dark
    /// corner of the window.
    public static func calmField(_ color: AmbientRGB) -> AmbientRGB {
        let grey = (color.r + color.g + color.b) / 3
        // A little more color than the average has: mixing a picture's
        // colors greys them, and the wash should still read as the picture.
        func saturate(_ v: Double) -> Double { max(0, grey + (v - grey) * 1.25) }
        let c = AmbientRGB(r: saturate(color.r), g: saturate(color.g), b: saturate(color.b))
        let peak = min(max(c.r, c.g, c.b), 1)
        guard peak > 0 else { return c }
        // Brightness eased into 0...fieldPeak: a white screen reaches the
        // peak, the dim backgrounds songs sit on still show, and darker
        // stays darker.
        let scale = fieldPeak * peak.squareRoot() / peak
        return AmbientRGB(r: c.r * scale, g: c.g * scale, b: c.b * scale)
    }

    /// Two fields close enough that changing to the new one wouldn't show:
    /// left as they are, so a clock ticking on a slide doesn't redraw the
    /// window.
    public static func nearlySame(_ a: [AmbientRGB]?, _ b: [AmbientRGB]?, within tolerance: Double = 0.02) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        guard a.count == b.count else { return false }
        return zip(a, b).allSatisfy {
            abs($0.r - $1.r) <= tolerance && abs($0.g - $1.g) <= tolerance && abs($0.b - $1.b) <= tolerance
        }
    }

    /// Kept below the slides: no brighter than 0.6, a little less saturated,
    /// and never so dark it reads as black.
    public static func calm(_ color: AmbientRGB) -> AmbientRGB {
        let high = max(color.r, color.g, color.b)
        guard high > 0 else { return color }
        let grey = (color.r + color.g + color.b) / 3
        func desaturate(_ v: Double) -> Double { grey + (v - grey) * 0.85 }
        var c = AmbientRGB(r: desaturate(color.r), g: desaturate(color.g), b: desaturate(color.b))
        let peak = max(c.r, c.g, c.b)
        let target = min(max(peak, 0.3), 0.6)
        let scale = peak > 0 ? target / peak : 1
        c = AmbientRGB(r: c.r * scale, g: c.g * scale, b: c.b * scale)
        return c
    }
}
