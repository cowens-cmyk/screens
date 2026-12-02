import PresenterCore
import SlideScene
import SwiftUI

/// Right-click › When Video Ends on a slide with a video: Next Slide (the
/// default), Hold Last Frame, Fade to Black, Clear or Loop. Stored on the
/// slide (SlideVideoEnd), so the same video can end differently elsewhere.
struct SlideVideoEndMenu: View {
    let model: AppModel
    let presentationID: String
    let slide: Slide

    var body: some View {
        if let current = Self.choice(for: slide, model: model) {
            Menu("When Video Ends") {
                ForEach(SlideVideoEnd.Choice.allCases) { choice in
                    Toggle(choice == .next ? "\(choice.title) (Default)" : choice.title, isOn: Binding(
                        get: { current == choice },
                        set: { _ in set(choice) }))
                }
            }
        }
    }

    private func set(_ choice: SlideVideoEnd.Choice) {
        let stored = choice.stored
        _ = model.updateSlide(presentationID: presentationID, slideID: slide.id, undoLabel: "When Video Ends") { slide in
            slide.videoEnd = stored.end
            if var background = slide.background {
                background.loops = stored.loops
                slide.background = background
            }
        }
    }

    /// The ticked choice for a slide with a video; nil for one without.
    static func choice(for slide: Slide, model: AppModel) -> SlideVideoEnd.Choice? {
        if let background = slide.background, let item = model.media(background.mediaId), item.mediaKind == .video {
            return SlideVideoEnd.choice(slideEnd: slide.videoEnd, video: item, cueLoops: background.loops)
        }
        for object in slide.objects {
            if let id = SlideSceneBuilder.fillMediaID(object), let item = model.media(id), item.mediaKind == .video {
                return SlideVideoEnd.choice(slideEnd: slide.videoEnd, video: item, cueLoops: nil)
            }
        }
        return nil
    }

    /// The tile's badge for what the video does at its end.
    static func symbol(_ choice: SlideVideoEnd.Choice) -> String {
        switch choice {
        case .next: "arrow.right.to.line"
        case .hold: "pause.rectangle"
        case .fadeToBlack: "circle.lefthalf.filled"
        case .stop: "xmark.square"
        case .loop: "repeat"
        }
    }
}
