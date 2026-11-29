import AppKit
import CoreText
import Foundation
import Metal
import XCTest
@testable import PresenterCore
@testable import RenderEngine
@testable import SlideScene

/// Not a test: sermon slides as Screens builds them on a design-system
/// series theme (SermonDesignSystemTheme), through the same path the
/// screens use: the room's scene, the livestream's lower third (the
/// theme's routed design), and the side TVs' version. Runs only with
/// SERMON_SAMPLE_DIR (fonts/ and the A–F backgrounds in it); writes theme/*.png.
@MainActor
final class SermonThemeRenderRun: XCTestCase {

    func testThemeRender() throws {
        guard let dir = ProcessInfo.processInfo.environment["SERMON_SAMPLE_DIR"] else { throw XCTSkip("not requested") }
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal") }
        let root = URL(fileURLWithPath: dir)
        for font in try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("fonts"), includingPropertiesForKeys: nil) {
            CTFontManagerRegisterFontsForURL(font as CFURL, .process, nil)
        }
        let pictures = [
            "bg-s": "A-Scripture-Background.jpg", "bg-p": "B-Point-Background.jpg", "bg-ps": "C-Point-Scripture-Background.jpg",
            "bar-s": "D-Scripture-Lower-Third.png", "bar-p": "E-Point-Lower-Third.png", "bar-ps": "F-Point-Scripture-Lower-Third.png",
        ]
        let theme = SermonDesignSystemTheme.make(SermonDesignFiles(
            name: "God's Promise", scriptureBackground: "bg-s", pointBackground: "bg-p", pointScriptureBackground: "bg-ps",
            scriptureBar: "bar-s", pointBar: "bar-p", pointScriptureBar: "bar-ps"), id: "series")

        func slide(_ category: String, _ parts: [(String, String)]) -> Slide {
            var s = Slide(id: UUID().uuidString, name: category,
                          objects: parts.map { SlideObject(id: UUID().uuidString, objectKind: .text, name: $0.0, text: $0.1) })
            s.themeSlideName = category
            return s
        }
        let slides: [(String, Slide)] = [
            ("1_Scripture", slide(SermonSeriesTheme.scriptureCategory, [
                ("Verse", "\u{00B9}Then Joseph could not control himself before all those who stood by him. He cried, \u{201C}Make everyone go out from me.\u{201D} So no one stayed with him when Joseph made himself known to his brothers."),
                ("Reference", "Genesis 45:1 ESV")])),
            ("2_Point", slide(SermonSeriesTheme.pointCategory, [("Label", "Point 1"), ("Point", "The Lord is with me")])),
            ("3_PointNoLabel", slide(SermonSeriesTheme.pointCategory, [("Point", "The sovereign hand of God.")])),
            ("4_PointScripture", slide(SermonSeriesTheme.pointScriptureCategory, [
                ("Point", "He stops to worship"),
                ("Verse", "\u{00B9}So Israel took his journey with all that he had and came to Beersheba, and offered sacrifices to the God of his father Isaac."),
                ("Reference", "Genesis 46:1 ESV")])),
        ]
        let out = root.appendingPathComponent("theme")
        try? FileManager.default.removeItem(at: out)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let compositor = try Compositor()

        for (name, s) in slides {
            let category = s.themeSlideName!
            // The livestream: the design the theme routes the category to.
            let route = theme.streamDesigns?.first { $0.category == category }
            var lower = theme.scoped(toSlideID: route?.slideId)
            if var only = lower.slides?.first { only.name = category; lower.slides = [only] }
            let versions: [(String, Theme)] = [
                ("Wide", theme), ("LowerThird", lower), ("SideTV", SermonSideTVs.scoped(theme, category: category)!),
            ]
            for (version, used) in versions {
                // The art comes from the design: drawn here from its file
                // under the words, since this test has no media library.
                let design = SlideSceneBuilder.themeSlide(for: s, theme: used)!
                let artID = design.objects.first { $0.fill?.fillKind == .media }?.fill?.mediaId
                let scene = SlideSceneBuilder.scene(for: s, theme: used)
                let frame = try compositor.renderFrame(scene: scene, width: 1920, height: 1080, transparentBackground: true)
                let ctx = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                let full = CGRect(x: 0, y: 0, width: 1920, height: 1080)
                if version == "LowerThird" { ctx.setFillColor(gray: 0.62, alpha: 1); ctx.fill(full) }
                if let artID, let file = pictures[artID],
                   let art = NSImage(contentsOf: root.appendingPathComponent(file))?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    ctx.draw(art, in: full)
                }
                if let words = frame.cgImage { ctx.draw(words, in: full) }
                try NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
                    .write(to: out.appendingPathComponent("\(name)_\(version).png"))
            }
        }
    }
}
