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
