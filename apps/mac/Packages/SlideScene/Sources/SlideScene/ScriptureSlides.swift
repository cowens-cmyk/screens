import CoreGraphics
import Foundation
import PresenterCore
import RenderEngine

/// Turns a fetched passage into slides laid out by the theme's "Bible" slide.
/// Text is measured against that slide's real placeholder (font, size,
/// insets) at full size, so a slide only ends where the next verse wouldn't
/// fit, and the next slide begins with that verse.
public enum ScriptureSlideBuilder {

    public static let themeSlideName = "Bible"
    /// The Scripture theme's design for the weekly verse shown after the
    /// announcements; new passages use it when the theme has it.
    public static let announcementsThemeSlideName = "Announcements Scripture"
    public static let scriptureObjectName = "Verse"
    public static let referenceObjectName = "Reference"

    public static func slides(
        for passage: BiblePassage,
        format: ScriptureFormat,
        theme: Theme?,
        themeSlideName: String = themeSlideName,
        canvasSize: CGSize = SlideSceneBuilder.canvasSize
    ) -> [Slide] {
        let probe = Slide(id: "probe", name: "", objects: [], themeSlideName: themeSlideName)
        let template = SlideSceneBuilder.themeSlide(for: probe, theme: theme)
        let textPlaceholders = template?.objects.filter { $0.objectKind == .text } ?? []
        // A template with its own reference box gets the reference there;
        // otherwise it follows the verses in the same box.
        let separateReference = textPlaceholders.count >= 2
        let book = passage.reference.book
        let abbreviation = passage.translation.abbreviation

        // Every slide shows the whole passage's reference, so it reads the
        // same throughout (and holds still while the verses change).
        let wholeReference = "\(passage.versesReference) \(abbreviation)"
        func referenceLine(_ page: ScripturePage) -> String { wholeReference }
        func objects(text: String, reference: String) -> [SlideObject] {
            if separateReference {
                return [
                    SlideObject(id: UUID().uuidString, objectKind: .text, name: scriptureObjectName, text: text),
                    SlideObject(id: UUID().uuidString, objectKind: .text, name: referenceObjectName, text: reference),
                ]
            }
            return [SlideObject(
                id: UUID().uuidString, objectKind: .text, name: scriptureObjectName,
                text: "\(text)\n\(reference)")]
        }
        func fits(_ text: String) -> Bool {
            guard let template else { return text.count <= 280 }
            let reference = wholeReference
            let candidate = objects(text: text, reference: reference)
            let assignments = SlideSceneBuilder.placeholderAssignments(for: candidate, in: template)
            let item = SlideSceneBuilder.renderItem(
                for: candidate[0], theme: theme, placeholder: assignments[candidate[0].id], in: canvasSize)
            guard case .text(var styled) = item.content else { return true }
            // Measure at the theme's full size, never shrunk: scripture stays
            // the same size on every slide and a long passage gets more slides.
            styled.autoShrink = false
            return !TextRasterizer.overflows(styled, sceneFrame: item.frame.size)
        }

        let pages = ScripturePaginator.paginate(passage.verses, format: format, fits: fits)
        return pages.map { page in
            var slide = Slide(
                id: UUID().uuidString, name: page.reference(book: book),
                objects: objects(text: page.text, reference: referenceLine(page)))
            slide.themeSlideName = themeSlideName
            return slide
        }
    }

    public static func presentation(
        for passage: BiblePassage,
        format: ScriptureFormat,
        theme: Theme?,
        themeSlideName: String = themeSlideName,
        folder: String? = nil
    ) -> Presentation {
        var presentation = Presentation(
            id: UUID().uuidString,
            name: "\(passage.reference.display) (\(passage.translation.abbreviation))",
            presentationKind: .deck,
            themeId: theme?.id ?? "",
            folder: folder,
            slides: slides(for: passage, format: format, theme: theme, themeSlideName: themeSlideName)
        )
        presentation.category = PresentationTypes.bible
        if let copyright = passage.copyright, !copyright.isEmpty {
            for index in presentation.slides.indices { presentation.slides[index].notes = copyright }
        }
        return presentation
    }
}
