import Foundation
import Testing
@testable import PresenterCore

struct SlideVideoEndTests {
    func video(folder: String? = "Videos", end: MediaEndAction? = nil, loops: Bool? = nil) -> MediaItem {
        var item = MediaItem(
            id: "v", name: "Clip", mediaKind: .video, classification: .foreground, fileHash: "h",
            fileName: "clip.mp4", fileStatus: .ready, statusDetail: "", tags: [], favorite: false,
            collections: [], loops: false)
        item.folder = folder
        item.endAction = end
        item.loopOverride = loops
        return item
    }

    @Test func aVideoThatPlaysOnceGoesToTheNextSlideByDefault() {
        let outcome = SlideVideoEnd.outcome(
            slideAdvance: nil, presentationAdvance: nil, slideEnd: nil, video: video(), inFront: true, cueLoops: false)
        #expect(outcome == .advance(AutoAdvance(delaySeconds: 0, afterPlayback: true)))
    }

    @Test func holdFadeAndClearDoWhatTheySay() {
        func run(_ end: MediaEndAction?, slide: MediaEndAction? = nil) -> SlideVideoEnd.Outcome {
            SlideVideoEnd.outcome(slideAdvance: nil, presentationAdvance: nil, slideEnd: slide,
                                  video: video(end: end), inFront: true, cueLoops: false)
        }
        #expect(run(.hold) == .hold)
        #expect(run(.fadeToBlack) == .clear(fade: true))
        #expect(run(.stop) == .clear(fade: false))
        #expect(run(.hold, slide: .next) == .advance(AutoAdvance(delaySeconds: 0, afterPlayback: true)), "the slide's own choice wins")
    }

    @Test func loopsAndBackgroundsNeverEnd() {
        #expect(SlideVideoEnd.outcome(slideAdvance: nil, presentationAdvance: nil, slideEnd: nil,
                                      video: video(), inFront: true, cueLoops: true) == .none)
        #expect(SlideVideoEnd.outcome(slideAdvance: nil, presentationAdvance: nil, slideEnd: nil,
                                      video: video(), inFront: false, cueLoops: nil) == .none)
        #expect(SlideVideoEnd.outcome(slideAdvance: nil, presentationAdvance: nil, slideEnd: nil,
                                      video: video(folder: "Worship Backgrounds"), inFront: true, cueLoops: nil) == .none,
                "a worship background loops by default")
    }

    @Test func theSlidesOwnAutoAdvanceWins() {
        let own = AutoAdvance(delaySeconds: 5, afterPlayback: nil)
        #expect(SlideVideoEnd.outcome(slideAdvance: own, presentationAdvance: nil, slideEnd: .hold,
                                      video: video(end: .hold), inFront: true, cueLoops: false) == .advance(own))
        #expect(SlideVideoEnd.outcome(slideAdvance: nil, presentationAdvance: nil, slideEnd: nil,
                                      video: nil, inFront: true, cueLoops: nil) == .none)
    }

    @Test func theTickedChoice() {
        #expect(SlideVideoEnd.choice(slideEnd: nil, video: video(), cueLoops: false) == .next)
        #expect(SlideVideoEnd.choice(slideEnd: .hold, video: video(), cueLoops: false) == .hold)
        #expect(SlideVideoEnd.choice(slideEnd: nil, video: video(), cueLoops: true) == .loop)
        #expect(SlideVideoEnd.Choice.loop.stored.loops)
    }
}

/// The live controls decide a slide's video end with SlideVideoEnd, and the
/// slide's right-click offers When Video Ends (found Dec 1: a video set to
/// Next sat on its last frame inside a presentation).
@Test func slidesUseTheVideoEndRule() throws {
    let sweep = try SourceSweep.app()
    let controls = try #require(sweep.file("ServiceControls.swift")).text
    #expect(controls.contains("if case .advance(let advance) = videoEndOutcome(slide: slide, presentation: presentation) { return advance }"))
    #expect(controls.contains("armVideoEndClear(for: slide, in: presentation)"))
    let grid = try #require(sweep.file("PresentGridView.swift")).text
    #expect(grid.contains("SlideVideoEndMenu(model: model, presentationID: presentation.id, slide: slide)"))
}
