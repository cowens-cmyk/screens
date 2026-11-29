import Foundation

/// How the Transition (the sermon bumper before the message) and slides
/// built on a video play, so a click plays the video once on every screen
/// and its end walks on.
///
/// On Nov 29 the bumper was dropped onto the Transition's slide as a
/// looping background video ("until replaced"), which the move on at the
/// video's end doesn't read as the slide's video: the message came up the
/// moment the bumper started, under it, and the screens went dark when it
/// ended. The bumper had also been added again as the message's first
/// slide, so after the Transition it played a second time and held its
/// last frame (no move on of its own).
public enum TransitionPlayback {

    /// The Transition's slide as it plays: a video on it is a foreground
    /// video that plays once on the videos layer (seen on the audience
    /// screens and the livestream, never ambient), and the slide moves on
    /// when it ends unless it was given timing of its own.
    public static func normalized(_ slide: Slide, isVideo: (String) -> Bool) -> Slide {
        guard var background = slide.background, !background.mediaId.isEmpty, isVideo(background.mediaId)
        else { return slide }
        var out = slide
        background.layer = .videos
        background.classification = .foreground
        background.loops = false
        background.mode = nil
        out.background = background
        if out.autoAdvance == nil {
            out.autoAdvance = AutoAdvance(delaySeconds: 0, afterPlayback: true)
        }
        return out
    }

    /// The videos the Transition plays, to skip when the message starts
    /// with the same video again.
    public static func videoIDs(of transition: Presentation, isVideo: (String) -> Bool) -> Set<String> {
        Set(transition.slides.compactMap { slide in
            slide.background.map(\.mediaId).flatMap { isVideo($0) ? $0 : nil }
        })
    }

    /// Where the message starts after the Transition: its first slide that
    /// isn't the Transition's video again. Nil when every slide is.
    public static func firstSlide(of slides: [Slide], skipping videoIDs: Set<String>) -> Int? {
        guard !videoIDs.isEmpty else { return slides.isEmpty ? nil : 0 }
        return slides.firstIndex { slide in
            guard let id = slide.background?.mediaId, !id.isEmpty else { return true }
            return !videoIDs.contains(id)
        }
    }

    /// The slide's timing, else the timing set on its video in the Media
    /// inspector ("Video End"): a video set to move on when it finishes
    /// does so on any slide it's dropped on.
    public static func advance(
        slide: AutoAdvance?, presentation: AutoAdvance?, video: AutoAdvance?
    ) -> AutoAdvance? {
        if let own = slide ?? presentation { return own }
        guard let video, video.afterPlayback == true else { return nil }
        return AutoAdvance(delaySeconds: video.delaySeconds, afterPlayback: true)
    }
}
