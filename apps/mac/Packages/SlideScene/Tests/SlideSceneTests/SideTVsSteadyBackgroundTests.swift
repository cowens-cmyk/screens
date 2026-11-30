import Foundation
import XCTest
@testable import PresenterCore
@testable import RenderEngine
@testable import SlideScene

/// The side TVs through a message on a series theme, as Screens draws them:
/// from a point to a scripture the background holds at full and only the
/// words cross (on Nov 29 they flashed on every change).
final class SideTVsSteadyBackgroundTests: XCTestCase {

    func testThePointToScriptureChangeKeepsTheBackgroundUp() throws {
        let theme = SermonDesignSystemTheme.make(SermonDesignFiles(
            name: "God's Promise", scriptureBackground: "bg-s", pointBackground: "bg-p", pointScriptureBackground: "bg-ps",
            scriptureBar: "bar-s", pointBar: "bar-p", pointScriptureBar: "bar-ps"), id: "series")
        func slide(_ category: String, _ parts: [(String, String)]) -> Slide {
            var s = Slide(id: UUID().uuidString, name: category,
                          objects: parts.map { SlideObject(id: UUID().uuidString, objectKind: .text, name: $0.0, text: $0.1) })
            s.themeSlideName = category
            return s
        }
        func sideTVs(_ s: Slide) -> RenderScene {
            SlideSceneBuilder.scene(for: s, theme: SermonSideTVs.scoped(theme, category: s.themeSlideName!)!)
        }
        let point = sideTVs(slide(SermonSeriesTheme.pointCategory, [("Label", "Point 1"), ("Point", "The Lord is with me")]))
        let scripture = sideTVs(slide(SermonSeriesTheme.scriptureCategory, [
            ("Verse", "Then Joseph could not control himself before all those who stood by him."), ("Reference", "Genesis 45:1 ESV")]))
        let point2 = sideTVs(slide(SermonSeriesTheme.pointCategory, [("Point", "He stops to worship")]))

        for (from, to) in [(point, scripture), (scripture, point2)] {
            for progress in [0.25, 0.5, 0.75] {
                let mid = SceneTransitionEngine.composite(
                    previous: from, target: to, transition: SceneTransition(kind: .dissolve, duration: 0.5),
                    progress: progress, layers: Set(LayerKind.allCases))
                let art = mid.layers.flatMap(\.items).filter { $0.content.mediaID != nil }
                XCTAssertEqual(art.count, 1, "one background, not two crossing")
                XCTAssertEqual(art.first?.content.mediaID, "bg-p")
                XCTAssertEqual(art.first?.opacity ?? 0, 1, accuracy: 0.0001, "the background never dims")
            }
        }
    }
}
