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

    @Test func theFieldFollowsWhereEachColorIsOnTheScreen() throws {
        let blue = AmbientRGB(r: 0.1, g: 0.3, b: 0.9), red = AmbientRGB(r: 0.9, g: 0.15, b: 0.2)
        let field = try #require(AmbientColors.field(pixels: image { x, _ in x < 16 ? red : blue }, width: 32, height: 18))
        #expect(field.count == AmbientColors.fieldColumns * AmbientColors.fieldRows)
        for row in 0 ..< AmbientColors.fieldRows {
            let left = field[row * AmbientColors.fieldColumns]
            let right = field[row * AmbientColors.fieldColumns + AmbientColors.fieldColumns - 1]
            #expect(left.r > left.b, "red on the left")
            #expect(right.b > right.r, "blue on the right")
        }
    }

    @Test func theFieldStaysAWashUnderTheSlides() throws {
        let white = AmbientRGB(r: 1, g: 1, b: 1)
        let field = try #require(AmbientColors.field(pixels: image { _, _ in white }, width: 32, height: 18))
        #expect(field.allSatisfy { max($0.r, $0.g, $0.b) <= 0.40 + 1e-9 })
    }

    @Test func colorShowsThroughWhiteWords() throws {
        // A purple background with a white line of text across the middle.
        let purple = AmbientRGB(r: 0.45, g: 0.1, b: 0.7), white = AmbientRGB(r: 1, g: 1, b: 1)
        let field = try #require(AmbientColors.field(pixels: image { _, y in (8 ... 9).contains(y) ? white : purple }, width: 32, height: 18))
        let middle = field[AmbientColors.fieldColumns + 1]
        #expect(middle.b > middle.g + 0.1, "still purple, not grey")
    }

    @Test func aDarkCornerStaysDark() throws {
        let black = AmbientRGB(r: 0, g: 0, b: 0), gold = AmbientRGB(r: 0.95, g: 0.7, b: 0.25)
        let field = try #require(AmbientColors.field(pixels: image { x, y in (x < 12 && y > 8) ? black : gold }, width: 32, height: 18))
        let lowerLeft = field[(AmbientColors.fieldRows - 1) * AmbientColors.fieldColumns]
        let upperRight = field[AmbientColors.fieldColumns - 1]
        #expect(max(lowerLeft.r, lowerLeft.g, lowerLeft.b) < max(upperRight.r, upperRight.g, upperRight.b))
    }

    @Test func aBlackScreenGivesNoField() {
        #expect(AmbientColors.field(pixels: image { _, _ in AmbientRGB(r: 0.01, g: 0.01, b: 0.01) }, width: 32, height: 18) == nil)
    }

    @Test func aTinyChangeIsLeftAlone() {
        let a = [AmbientRGB(r: 0.2, g: 0.3, b: 0.4)], b = [AmbientRGB(r: 0.21, g: 0.29, b: 0.4)]
        #expect(AmbientColors.nearlySame(a, b))
        #expect(!AmbientColors.nearlySame(a, [AmbientRGB(r: 0.3, g: 0.3, b: 0.4)]))
        #expect(!AmbientColors.nearlySame(a, nil))
        #expect(AmbientColors.nearlySame(nil, nil))
    }

    @Test func blackGivesTheDefaults() {
        #expect(AmbientColors.pick(pixels: image { _, _ in AmbientRGB(r: 0.01, g: 0.01, b: 0.01) }, width: 32, height: 18) == nil)
    }
}
