import Foundation
import Testing
@testable import PresenterCore

struct AmbientColorsTests {
    func image(_ color: (Int, Int) -> AmbientRGB, width: Int = 32, height: Int = 18) -> [AmbientRGB] {
        (0 ..< height).flatMap { y in (0 ..< width).map { x in color(x, y) } }
    }

    @Test func warmPictureMakesWarmGlows() throws {
        let gold = AmbientRGB(r: 0.95, g: 0.7, b: 0.25)
        let picked = try #require(AmbientColors.pick(pixels: image { _, _ in gold }, width: 32, height: 18))
        #expect(picked.topRight.r > picked.topRight.b)
        #expect(max(picked.topRight.r, picked.topRight.g, picked.topRight.b) <= 0.6 + 1e-9, "kept below the slides")
    }

    @Test func eachGlowTakesItsCorner() throws {
        let blue = AmbientRGB(r: 0.1, g: 0.3, b: 0.9), red = AmbientRGB(r: 0.9, g: 0.15, b: 0.2)
        let pixels = image { x, y in (x > 16 && y < 9) ? blue : red }
        let picked = try #require(AmbientColors.pick(pixels: pixels, width: 32, height: 18))
        #expect(picked.topRight.b > picked.topRight.r)
        #expect(picked.lowerLeft.r > picked.lowerLeft.b)
    }

    @Test func blackGivesTheDefaults() {
        #expect(AmbientColors.pick(pixels: image { _, _ in AmbientRGB(r: 0.01, g: 0.01, b: 0.01) }, width: 32, height: 18) == nil)
    }
}
