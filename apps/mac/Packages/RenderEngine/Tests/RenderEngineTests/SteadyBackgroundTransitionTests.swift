import CoreGraphics
import XCTest
@testable import RenderEngine

/// A message's background stays up while its words change (the side TVs
/// flashed on every slide on Nov 29).
final class SteadyBackgroundTransitionTests: XCTestCase {
    private let canvas = CGSize(width: 1920, height: 1080)

    private func slide(backgroundID: String, media: String, words: String) -> RenderScene {
        var scene = RenderScene(canvasSize: canvas)
        scene.addItem(RenderItem(id: backgroundID, frame: CGRect(origin: .zero, size: canvas),
                                 content: .media(id: media)), to: .slide)
        scene.addItem(RenderItem(id: "words-\(words)", frame: CGRect(x: 110, y: 270, width: 1700, height: 500),
                                 content: .text(StyledText(string: words, fontSize: 80))), to: .slide)
        return scene
    }

    private func items(_ scene: RenderScene) -> [RenderItem] {
        scene.layers.first { $0.kind == .slide }?.items ?? []
    }

    /// A point then a scripture: different designs (their background items
    /// have their own ids) on the same series picture. The picture holds at
    /// full the whole way; only the words cross.
    func testTheSamePictureOnAnotherDesignHoldsStill() {
        let point = slide(backgroundID: "point-design-art", media: "series-bg", words: "THE LORD IS WITH ME")
        let scripture = slide(backgroundID: "bible-design-art", media: "series-bg", words: "Then Joseph could not control himself")
        for progress in [0.25, 0.5, 0.75] {
            let mid = SceneTransitionEngine.composite(
                previous: point, target: scripture, transition: SceneTransition(kind: .dissolve, duration: 0.5),
                progress: progress, layers: [.slide])
            let pictures = items(mid).filter { $0.content.mediaID == "series-bg" }
            XCTAssertEqual(pictures.count, 1, "one copy of the background, not two crossing")
            XCTAssertEqual(pictures.first?.opacity ?? 0, 1, accuracy: 0.0001, "the background never dims")
            let words = items(mid).filter { SceneTransitionEngine.isText($0) }
            XCTAssertEqual(words.count, 2, "the words cross")
        }
    }

    /// A different full-screen picture (a picture slide, or another
    /// background) fades up over the old one, which stays at full under it:
    /// no point in the change is darker than either picture.
    func testANewFullScreenPictureFadesUpOverTheOld() {
        let first = slide(backgroundID: "slide-1", media: "picture-1", words: "One")
        let second = slide(backgroundID: "slide-2", media: "picture-2", words: "Two")
        let mid = SceneTransitionEngine.composite(
            previous: first, target: second, transition: SceneTransition(kind: .dissolve, duration: 0.5),
            progress: 0.5, layers: [.slide])
        let old = items(mid).first { $0.content.mediaID == "picture-1" }
        let new = items(mid).first { $0.content.mediaID == "picture-2" }
        XCTAssertEqual(old?.opacity ?? 0, 1, accuracy: 0.0001, "the outgoing picture stays at full underneath")
        XCTAssertEqual(new?.opacity ?? 0, 0.5, accuracy: 0.0001)
        let order = items(mid).map(\.id)
        XCTAssertLessThan(order.firstIndex { $0.hasPrefix("slide-1") }!, order.firstIndex(of: "slide-2")!,
                          "old under new")
    }

    /// Smaller pictures still dissolve as before.
    func testAPartialPictureStillDissolves() {
        var a = RenderScene(canvasSize: canvas), b = RenderScene(canvasSize: canvas)
        a.addItem(RenderItem(id: "logo-a", frame: CGRect(x: 100, y: 100, width: 300, height: 200), content: .media(id: "a")), to: .slide)
        b.addItem(RenderItem(id: "logo-b", frame: CGRect(x: 100, y: 100, width: 300, height: 200), content: .media(id: "b")), to: .slide)
        let mid = SceneTransitionEngine.composite(
            previous: a, target: b, transition: SceneTransition(kind: .dissolve, duration: 0.5), progress: 0.5, layers: [.slide])
        XCTAssertEqual(items(mid).first { $0.content.mediaID == "a" }?.opacity ?? 0, 0.5, accuracy: 0.0001)
        XCTAssertEqual(items(mid).first { $0.content.mediaID == "b" }?.opacity ?? 0, 0.5, accuracy: 0.0001)
    }
}
