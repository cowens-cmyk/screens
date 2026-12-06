import CoreGraphics
import XCTest
@testable import RenderEngine

/// Dec 6: from the announcements to the scripture, the opening song's
/// background (up until replaced, under everything) flashed for about a
/// second. The scripture design fills the screen with a video of its own on
/// the slide layer; the slide didn't wait for its first frame, and the
/// announcement picture faded out on the media clock (0.7 s) while the
/// slide came up on its own (0.2 s).
final class SlideCoverHandoverTests: XCTestCase {
    private let canvas = CGSize(width: 1920, height: 1080)
    private let slideDissolve = SceneTransition(kind: .dissolve, duration: 0.2)
    private let mediaDissolve = SceneTransition(kind: .dissolve, duration: 0.7)

    private final class Pictures: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: Set<String> = []
        func add(_ id: String) { lock.lock(); ids.insert(id); lock.unlock() }
        func ready(_ id: String) -> Bool { lock.lock(); defer { lock.unlock() }; return ids.contains(id) }
    }

    private func full(_ id: String, media: String) -> RenderItem {
        RenderItem(id: id, frame: CGRect(origin: .zero, size: canvas), content: .media(id: media))
    }

    private func announcement() -> RenderScene {
        var scene = RenderScene(canvasSize: canvas)
        scene.addItem(full("live-media-loopingVideos", media: "song-bg"), to: .loopingVideos)
        scene.addItem(full("live-media-stillGraphics", media: "announcement"), to: .stillGraphics)
        return scene
    }

    private func scripture(under background: String = "song-bg") -> RenderScene {
        var scene = RenderScene(canvasSize: canvas)
        scene.addItem(full("live-media-loopingVideos", media: background), to: .loopingVideos)
        scene.addItem(full("verse-design-art", media: "rising-light"), to: .slide)
        scene.addItem(RenderItem(id: "verse-words", frame: CGRect(x: 110, y: 270, width: 1700, height: 500),
                                 content: .text(StyledText(string: "Then Jacob called his sons", fontSize: 80))), to: .slide)
        return scene
    }

    private func song(_ background: String) -> RenderScene {
        var scene = RenderScene(canvasSize: canvas)
        scene.addItem(full("live-media-loopingVideos", media: background), to: .loopingVideos)
        scene.addItem(RenderItem(id: "lyrics", frame: CGRect(x: 110, y: 270, width: 1700, height: 500),
                                 content: .text(StyledText(string: "O come O come Emmanuel", fontSize: 80))), to: .slide)
        return scene
    }

    private func opacity(of media: String, on kind: LayerKind, in scene: RenderScene) -> Double {
        scene.layers.first { $0.kind == kind }?.items
            .filter { $0.content.mediaID == media }.map(\.opacity).max() ?? 0
    }

    /// How much of the song's background shows: what's left after the
    /// layers above it, each covering by its opacity.
    private func songShowing(_ scene: RenderScene) -> Double {
        let announcement = opacity(of: "announcement", on: .stillGraphics, in: scene)
        let design = opacity(of: "rising-light", on: .slide, in: scene)
        return (1 - announcement) * (1 - design)
    }

    func testTheAnnouncementHoldsUntilTheScriptureDesignHasComeUpOverIt() {
        let pictures = Pictures()
        ["song-bg", "announcement"].forEach(pictures.add)
        let engine = SceneTransitionEngine(initial: announcement(), mediaReady: { pictures.ready($0) })
        let origin = Date()
        engine.push(scripture()) { $0 == .slide ? self.slideDissolve : self.mediaDissolve }

        // The design's video is still opening: the announcement stays up.
        for t in [0.05, 0.3, 0.6] {
            let frame = engine.scene(at: origin.addingTimeInterval(t))
            XCTAssertEqual(opacity(of: "announcement", on: .stillGraphics, in: frame), 1, accuracy: 0.0001, "t=\(t)")
            XCTAssertEqual(songShowing(frame), 0, accuracy: 0.0001, "t=\(t)")
        }

        // Its first frame comes: the scripture comes up over the announcement.
        pictures.add("rising-light")
        let landed = origin.addingTimeInterval(0.6)
        _ = engine.scene(at: landed)
        // In time order: drawing a moment retires what has finished by then.
        for t in stride(from: 0.0, through: 0.24, by: 0.02) {
            let frame = engine.scene(at: landed.addingTimeInterval(t))
            XCTAssertEqual(songShowing(frame), 0, accuracy: 0.0001, "the last song's background never shows (t=\(t))")
            if abs(t - 0.1) < 0.001 {
                XCTAssertEqual(opacity(of: "rising-light", on: .slide, in: frame), 0.5, accuracy: 0.05, "on the slide's 0.2 s")
                XCTAssertEqual(opacity(of: "announcement", on: .stillGraphics, in: frame), 1, accuracy: 0.0001)
            }
        }
        let after = engine.scene(at: landed.addingTimeInterval(0.25))
        XCTAssertEqual(opacity(of: "announcement", on: .stillGraphics, in: after), 0, "gone once the slide is up")
        XCTAssertEqual(opacity(of: "rising-light", on: .slide, in: after), 1)
    }

    func testFromTheScriptureTheNextSongsBackgroundIsUpAsTheDesignGoes() {
        let pictures = Pictures()
        ["song-bg", "rising-light", "next-song-bg"].forEach(pictures.add)
        let engine = SceneTransitionEngine(initial: scripture(), mediaReady: { pictures.ready($0) })
        let origin = Date()
        engine.push(song("next-song-bg")) { $0 == .slide ? self.slideDissolve : self.mediaDissolve }
        for t in stride(from: 0.0, through: 0.3, by: 0.02) {
            let frame = engine.scene(at: origin.addingTimeInterval(t))
            let design = opacity(of: "rising-light", on: .slide, in: frame)
            let next = opacity(of: "next-song-bg", on: .loopingVideos, in: frame)
            // The old song's background is under the next one at full; it
            // shows only where neither covers.
            XCTAssertEqual((1 - design) * (1 - next), 0, accuracy: 0.0001, "t=\(t)")
        }
        let after = engine.scene(at: origin.addingTimeInterval(0.25))
        XCTAssertEqual(opacity(of: "song-bg", on: .loopingVideos, in: after), 0, "the old background is gone with the design")
    }

    /// A slide with no full-screen picture of its own keeps the clocks as
    /// they were: the media fades on its own.
    func testPlainWordsKeepTheMediaClock() {
        let engine = SceneTransitionEngine(initial: announcement(), mediaReady: { _ in true })
        let origin = Date()
        engine.push(song("song-bg")) { $0 == .slide ? self.slideDissolve : self.mediaDissolve }
        XCTAssertEqual(engine.transition(on: .stillGraphics, at: origin.addingTimeInterval(0.01))?.duration, 0.7)
    }
}
