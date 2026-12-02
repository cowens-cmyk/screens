import Foundation

/// What a slide does when its video finishes: go on to the next slide (the
/// default for a video that plays once in front), hold its last frame, or
/// take the video down (faded, or at once).
///
/// In order: the slide's own Auto Advance or the presentation's Slide Show
/// timing; the slide's own When Video Ends (right-click on the slide); the
/// video's When It Ends (right-click in the media bin), its Next being the
/// default. A video that loops, or one playing behind the slide as its
/// background, never ends, so only its own Video End timing moves it on.
public enum SlideVideoEnd {
    public enum Outcome: Equatable, Sendable {
        case advance(AutoAdvance)
        case hold
        /// Take the video down at its end: faded, or at once.
        case clear(fade: Bool)
        /// No video, or one that doesn't end: nothing happens.
        case none
    }

    public static func outcome(
        slideAdvance: AutoAdvance?, presentationAdvance: AutoAdvance?, slideEnd: MediaEndAction?,
        video: MediaItem?, inFront: Bool, cueLoops: Bool?
    ) -> Outcome {
        if let own = slideAdvance ?? presentationAdvance { return .advance(own) }
        guard let video, video.mediaKind == .video else { return .none }
        let loops = cueLoops ?? video.playsLooping
        if loops || !inFront {
            // Its own Video End timing still counts (a looping one after one play).
            if let timing = video.autoAdvance, timing.afterPlayback == true {
                return .advance(AutoAdvance(delaySeconds: timing.delaySeconds, afterPlayback: true))
            }
            return .none
        }
        // Its own Video End timing (a delay after it ends) keeps its delay.
        let next = video.autoAdvance.flatMap { $0.afterPlayback == true
            ? AutoAdvance(delaySeconds: $0.delaySeconds, afterPlayback: true) : nil } ?? afterPlayback
        switch slideEnd ?? video.endAction {
        case .next?, nil: return .advance(next)
        case .hold?: return .hold
        case .fadeToBlack?: return .clear(fade: true)
        case .stop?: return .clear(fade: false)
        }
    }

    static let afterPlayback = AutoAdvance(delaySeconds: 0, afterPlayback: true)

    /// The choices on a video slide's right-click › When Video Ends.
    public enum Choice: String, CaseIterable, Identifiable, Sendable {
        case next, hold, fadeToBlack, stop, loop

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .next: "Next Slide"
            case .hold: "Hold Last Frame"
            case .fadeToBlack: "Fade to Black"
            case .stop: "Clear"
            case .loop: "Loop"
            }
        }

        /// What the slide stores: its end action, and whether its video loops.
        public var stored: (end: MediaEndAction?, loops: Bool) {
            switch self {
            case .next: (.next, false)
            case .hold: (.hold, false)
            case .fadeToBlack: (.fadeToBlack, false)
            case .stop: (.stop, false)
            case .loop: (nil, true)
            }
        }
    }

    /// The choice a slide shows as ticked.
    public static func choice(slideEnd: MediaEndAction?, video: MediaItem?, cueLoops: Bool?) -> Choice {
        if cueLoops ?? video?.playsLooping ?? false { return .loop }
        switch slideEnd ?? video?.endAction {
        case .hold?: return .hold
        case .fadeToBlack?: return .fadeToBlack
        case .stop?: return .stop
        default: return .next
        }
    }
}
