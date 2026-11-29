import Foundation
import Testing
@testable import PresenterCore

@Suite struct TransitionPlaybackTests {
    let bumper = "bumper"
    func isVideo(_ id: String) -> Bool { id == "bumper" || id == "other-video" }

    func slide(_ id: String, media: String?, layer: CueMediaLayer? = nil, advance: AutoAdvance? = nil) -> Slide {
        var s = Slide(id: id, name: id, objects: [])
        if let media {
            s.background = CueMedia(mediaId: media)
            s.background?.layer = layer
        }
        s.autoAdvance = advance
        return s
    }

    /// Nov 29: the bumper dropped on as a looping background "until
    /// replaced" plays once, in front, and moves on at its end.
    @Test func aBumperDroppedAsALoopingBackgroundPlaysOnceInFront() {
        var s = slide("t", media: bumper, layer: .loopingVideos)
        s.background?.classification = .background
        s.background?.mode = .untilReplaced
        let out = TransitionPlayback.normalized(s, isVideo: isVideo)
        #expect(out.background?.layer == .videos)
        #expect(out.background?.classification == .foreground)
        #expect(out.background?.loops == false)
        #expect(out.background?.mode == nil)
        #expect(out.autoAdvance == AutoAdvance(delaySeconds: 0, afterPlayback: true))
    }

    @Test func timingSetOnTheTransitionIsKept() {
        let s = slide("t", media: bumper, layer: .videos, advance: AutoAdvance(delaySeconds: 3))
        #expect(TransitionPlayback.normalized(s, isVideo: isVideo).autoAdvance == AutoAdvance(delaySeconds: 3))
    }

    @Test func aStillOnTheTransitionIsLeftAlone() {
        let s = slide("t", media: "picture", layer: .stillGraphics)
        #expect(TransitionPlayback.normalized(s, isVideo: isVideo) == s)
    }

    /// The message's first slide was the bumper again: the message starts
    /// on the series graphic after it.
    @Test func theMessageStartsAfterACopyOfTheBumper() {
        let slides = [slide("1", media: bumper, layer: .videos), slide("2", media: "series"), slide("3", media: "point")]
        #expect(TransitionPlayback.firstSlide(of: slides, skipping: [bumper]) == 1)
        #expect(TransitionPlayback.firstSlide(of: slides, skipping: []) == 0)
        #expect(TransitionPlayback.firstSlide(of: [slide("1", media: "series")], skipping: [bumper]) == 0)
        #expect(TransitionPlayback.firstSlide(of: [slide("1", media: bumper)], skipping: [bumper]) == nil)
        #expect(TransitionPlayback.firstSlide(of: [slide("1", media: nil)], skipping: [bumper]) == 0)
    }

    @Test func theTransitionsVideosAreItsVideoBackgrounds() {
        let p = Presentation(id: "p", name: "Transition", presentationKind: .deck, themeId: "",
                             slides: [slide("1", media: bumper), slide("2", media: "picture"), slide("3", media: nil)])
        #expect(TransitionPlayback.videoIDs(of: p, isVideo: isVideo) == [bumper])
    }

    /// "Next when finished" set on the video itself moves the slide on.
    @Test func aVideosOwnVideoEndTimingMovesItsSlideOn() {
        let video = AutoAdvance(delaySeconds: 0, afterPlayback: true)
        #expect(TransitionPlayback.advance(slide: nil, presentation: nil, video: video) == video)
        #expect(TransitionPlayback.advance(slide: nil, presentation: nil, video: AutoAdvance(delaySeconds: 5)) == nil)
        let own = AutoAdvance(delaySeconds: 9)
        #expect(TransitionPlayback.advance(slide: own, presentation: nil, video: video) == own)
        #expect(TransitionPlayback.advance(slide: nil, presentation: own, video: video) == own)
    }
}
