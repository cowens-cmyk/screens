import Foundation

/// Everything a presentation's slides do as they go up, gathered in one
/// place for the editor's Actions panel: each slide's actions, the stage
/// layout and livestream look a slide sets for itself, and the preset a
/// camera slide moves its camera to first.
public enum PresentationActions {
    /// How the panel groups them, so "every timer in this message" or
    /// "every stage change in this song" is one click.
    public enum Category: String, CaseIterable, Sendable, Identifiable {
        case stage, livestream, timers, lighting, cameras, other

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .stage: "Stage Display"
            case .livestream: "Livestream & Lower Thirds"
            case .timers: "Timers"
            case .lighting: "Lighting (Prism)"
            case .cameras: "Cameras"
            case .other: "Other"
            }
        }
    }

    /// Kinds old slides and macros may still carry that the app no longer
    /// runs (music, capture, Looks, overlays, signage). They're listed so
    /// they can be found and removed.
    public static let retiredKinds: Set<SlideActionKind> = [
        .clearAudio, .clearSignage, .switchOutputPreset, .captureStart, .captureStop,
        .fireOverlay, .dismissOverlay, .setSignage, .setScreenSource,
        .enableAudioInput, .disableAudioInput, .fireAudio, .fireAudioPlaylist,
    ]

    public static func category(of action: SlideAction) -> Category {
        switch action.kind {
        case .setStageMode, .setConfidenceLayout: .stage
        case .setStreamMode: .livestream
        case .timerStart, .timerPause, .timerReset, .timerConfigure: .timers
        case .midiOut where PrismScenes.isPrism(action): .lighting
        default: .other
        }
    }

    /// One slide's share: only slides that do something are summarised.
    public struct SlideSummary: Equatable, Sendable, Identifiable {
        public var slideID: String
        /// Where the slide sits in the presentation, from 0.
        public var index: Int
        public var actions: [SlideAction]
        /// The stage layout this slide brings up (or the audience screen).
        public var stageLayoutID: String?
        /// This slide's own livestream look, over its presentation's.
        public var streamDesign: StreamDesign?
        /// The cameras that move to a preset before the slide goes up.
        public var cameraMoves: [CameraSlides.Shot]

        public var id: String { slideID }

        /// What the panel's count and the toolbar badge add up.
        public var count: Int {
            actions.count + (stageLayoutID == nil ? 0 : 1) + (streamDesign == nil ? 0 : 1) + cameraMoves.count
        }

        public var categories: Set<Category> {
            var found = Set(actions.map(PresentationActions.category(of:)))
            if stageLayoutID != nil { found.insert(.stage) }
            if streamDesign != nil { found.insert(.livestream) }
            if !cameraMoves.isEmpty { found.insert(.cameras) }
            return found
        }

        /// Actions that do nothing any more.
        public var retired: [SlideAction] { actions.filter { retiredKinds.contains($0.kind) } }
    }

    public static func summary(of slide: Slide, at index: Int) -> SlideSummary {
        let layout = slide.stageLayoutId.flatMap { $0.isEmpty ? nil : $0 }
        return SlideSummary(
            slideID: slide.id, index: index, actions: slide.actions ?? [],
            stageLayoutID: layout, streamDesign: slide.streamDesign,
            cameraMoves: CameraSlides.moves(on: slide))
    }

    /// The slides that do something, in presentation order.
    public static func summaries(of presentation: Presentation) -> [SlideSummary] {
        presentation.slides.enumerated().compactMap { index, slide in
            let summary = summary(of: slide, at: index)
            return summary.count == 0 ? nil : summary
        }
    }

    /// The number on the toolbar's Actions button.
    public static func count(in presentation: Presentation) -> Int {
        presentation.slides.enumerated().reduce(0) { $0 + summary(of: $1.element, at: $1.offset).count }
    }

    /// Per category, how many things in the presentation belong to it.
    public static func counts(in presentation: Presentation) -> [Category: Int] {
        var counts: [Category: Int] = [:]
        for summary in summaries(of: presentation) {
            for action in summary.actions { counts[category(of: action), default: 0] += 1 }
            if summary.stageLayoutID != nil { counts[.stage, default: 0] += 1 }
            if summary.streamDesign != nil { counts[.livestream, default: 0] += 1 }
            if !summary.cameraMoves.isEmpty { counts[.cameras, default: 0] += summary.cameraMoves.count }
        }
        return counts
    }

    /// One thing a slide does, for a read-only listing (the plan row's
    /// hover summary).
    public enum Entry: Equatable, Sendable {
        case action(SlideAction)
        case stageLayout(String)
        case livestream(StreamDesign)
        case camera(CameraSlides.Shot)
    }

    /// Every entry with the slide it's on (from 0), grouped as the panel's
    /// filter groups them, in the order of `Category.allCases`, empty groups
    /// left out.
    public static func grouped(in presentation: Presentation) -> [(category: Category, entries: [(slide: Int, entry: Entry)])] {
        var groups: [Category: [(slide: Int, entry: Entry)]] = [:]
        for summary in summaries(of: presentation) {
            if let layout = summary.stageLayoutID { groups[.stage, default: []].append((summary.index, .stageLayout(layout))) }
            if let design = summary.streamDesign { groups[.livestream, default: []].append((summary.index, .livestream(design))) }
            for shot in summary.cameraMoves { groups[.cameras, default: []].append((summary.index, .camera(shot))) }
            for action in summary.actions { groups[category(of: action), default: []].append((summary.index, .action(action))) }
        }
        return Category.allCases.compactMap { category in
            groups[category].map { (category, $0) }
        }
    }
}
