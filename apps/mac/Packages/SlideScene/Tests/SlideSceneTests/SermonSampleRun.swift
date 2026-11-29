import AppKit
import CoreText
import Foundation
import Metal
import XCTest
@testable import PresenterCore
@testable import RenderEngine

/// Not a test: sample sermon slides drawn by Screens' own text engine, the
/// way a series theme would build them, in the three versions a sermon slide
/// needs (LED wall, livestream lower third, side TVs). Runs only with
/// SERMON_SAMPLE_DIR (fonts/, background.jpg, passage.automerge in it);
/// writes out/*.png.
final class SermonSampleRun: XCTestCase {

    static let gold = SceneColor(red: 0xC9 / 255, green: 0x9D / 255, blue: 0x58 / 255)
    static let ink = SceneColor(red: 0xF7 / 255, green: 0xF4 / 255, blue: 0xED / 255)
    static let muted = SceneColor(red: 0xF7 / 255, green: 0xF4 / 255, blue: 0xED / 255, alpha: 0.55)
    static let navy = SceneColor(red: 0x0E / 255, green: 0x1B / 255, blue: 0x2A / 255)

    enum Kind { case scripture(ref: String, version: String, verses: [(Int, String)]), point(label: String, title: String) }
    enum Version: String { case wide = "Wide", lowerThird = "LowerThird", sideTV = "SideTV" }

    /// The reference lockup: tracked gold reference, muted translation, a
    /// short gold rule under it. Same place on every slide of a version.
    static func lockup(_ text: String, _ version: String?, y: Double, size: Double, width: Double = 1920) -> [RenderItem] {
        let label = version.map { "\(text)   \($0)" } ?? text
        let runs = version.map { _ in
            [StyleRun(line: 0, column: text.count, length: label.count - text.count, fontName: "Gotham-Book", color: muted)]
        } ?? []
        return [
            RenderItem(id: "ref", frame: CGRect(x: 0, y: y, width: width, height: size * 1.6), content: .text(StyledText(
                string: label, fontName: "GothamBold", fontSize: size, color: gold, alignment: .center,
                tracking: size * 0.28, verticalAlignment: .middle, styleRuns: runs))),
            RenderItem(id: "rule", frame: CGRect(x: width / 2 - 28, y: y + size * 2.15, width: 56, height: 2), content: .solid(gold)),
        ]
    }

    /// Verse text with gold verse numbers, centered, in a fixed box.
    static func verses(_ verses: [(Int, String)], frame: CGRect, size: Double, vertical: SceneTextVerticalAlignment = .top) -> RenderItem {
        var text = ""
        var runs: [StyleRun] = []
        for (number, words) in verses {
            if !text.isEmpty { text += " " }
            let n = "\(number)"
            runs.append(StyleRun(line: 0, column: text.count, length: n.count, fontName: "GothamBold", fontSize: size * 0.55, color: gold))
            text += n + words
        }
        return RenderItem(id: "verses", frame: frame, content: .text(StyledText(
            string: text, fontName: "Gotham-Book", fontSize: size, color: ink, alignment: .center,
            lineHeightMultiple: 1.18, verticalAlignment: vertical, autoShrink: true, minFontSize: size * 0.6,
            balancedWrap: true, styleRuns: runs)))
    }

    static func scene(_ kind: Kind, _ version: Version) -> RenderScene {
        var items: [RenderItem] = []
        switch (kind, version) {
        case (.scripture(let ref, let v, let vs), .wide):
            items += lockup(ref, v, y: 78, size: 26)
            items.append(verses(vs, frame: CGRect(x: 210, y: 170, width: 1500, height: 560), size: 54))
        case (.scripture(let ref, let v, let vs), .sideTV):
            items += lockup(ref, v, y: 150, size: 34)
            items.append(verses(vs, frame: CGRect(x: 110, y: 270, width: 1700, height: 560), size: 76))
        case (.scripture(let ref, let v, let vs), .lowerThird):
            items += lockup(ref, v, y: 872, size: 19).filter { $0.id != "rule" }
            items.append(verses(vs, frame: CGRect(x: 260, y: 912, width: 1400, height: 140), size: 32))
        case (.point(let label, let title), .wide):
            items += lockup(label, nil, y: 150, size: 26)
            items.append(RenderItem(id: "title", frame: CGRect(x: 160, y: 230, width: 1600, height: 200), content: .text(StyledText(
                string: title, fontName: "GothamBlack", fontSize: 96, color: ink, alignment: .center,
                tracking: 2, verticalAlignment: .top, autoShrink: true, minFontSize: 60, balancedWrap: true))))
        case (.point(let label, let title), .sideTV):
            items += lockup(label, nil, y: 290, size: 36)
            items.append(RenderItem(id: "title", frame: CGRect(x: 160, y: 390, width: 1600, height: 420), content: .text(StyledText(
                string: title, fontName: "GothamBlack", fontSize: 150, color: ink, alignment: .center,
                tracking: 3, verticalAlignment: .top, autoShrink: true, minFontSize: 90, balancedWrap: true))))
        case (.point(let label, let title), .lowerThird):
            // Inside the point band's box (left, x 0–1318, y 869–1008).
            items += lockup(label, nil, y: 884, size: 19, width: 1318).filter { $0.id != "rule" }
            items.append(RenderItem(id: "title", frame: CGRect(x: 40, y: 928, width: 1238, height: 70), content: .text(StyledText(
                string: title, fontName: "GothamBlack", fontSize: 58, color: ink, alignment: .center,
                tracking: 1.5, verticalAlignment: .middle, autoShrink: true, minFontSize: 36))))
        }
        var scene = RenderScene(canvasSize: CGSize(width: 1920, height: 1080), background: SceneColor(red: 0, green: 0, blue: 0, alpha: 0))
        if let index = scene.layers.firstIndex(where: { $0.kind == .slide }) { scene.layers[index].items = items }
        return scene
    }

    func testSamples() async throws {
        guard let dir = ProcessInfo.processInfo.environment["SERMON_SAMPLE_DIR"] else { throw XCTSkip("not requested") }
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal") }
        let root = URL(fileURLWithPath: dir)
        for font in try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("fonts"), includingPropertiesForKeys: nil) {
            CTFontManagerRegisterFontsForURL(font as CFURL, .process, nil)
        }
        func picture(_ name: String) -> CGImage {
            NSImage(contentsOf: root.appendingPathComponent(name))!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        }
        let scriptureBackground = picture("A-Scripture-Background.jpg"), pointBackground = picture("B-Point-Background.jpg")
        let scriptureBand = picture("D-Scripture-Lower-Third.png"), pointBand = picture("E-Point-Lower-Third.png")
        // The added verse comes from the plan's own passage (Screens' Bible).
        let passage = try await Self.loadPassage(root.appendingPathComponent("passage.automerge"))
        let slides: [(String, Kind)] = [
            ("01_Genesis451", .scripture(ref: "GENESIS 45:1", version: "ESV", verses: [(1,
                "Then Joseph could not control himself before all those who stood by him. He cried, \u{201C}Make everyone go out from me.\u{201D} So no one stayed with him when Joseph made himself known to his brothers.")])),
            ("10_Point1", .point(label: "POINT 1", title: "THE LORD IS WITH ME")),
            ("XX_Added_Genesis4634", .scripture(ref: "GENESIS 46:3\u{2013}4", version: "ESV", verses: passage)),
        ]
        let out = root.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let compositor = try Compositor()
        for (name, kind) in slides {
            for version in [Version.wide, .lowerThird, .sideTV] {
                let frame = try compositor.renderFrame(scene: Self.scene(kind, version), width: 1920, height: 1080, transparentBackground: true)
                guard let words = frame.cgImage else { continue }
                let ctx = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                let full = CGRect(x: 0, y: 0, width: 1920, height: 1080)
                switch version {
                case .wide, .sideTV:
                    if case .point = kind { ctx.draw(pointBackground, in: full) } else { ctx.draw(scriptureBackground, in: full) }
                case .lowerThird:
                    // A camera stand-in (grey) under the church's own
                    // lower-third band; above the band it's transparent.
                    ctx.setFillColor(gray: 0.62, alpha: 1); ctx.fill(full)
                    if case .point = kind { ctx.draw(pointBand, in: full) } else { ctx.draw(scriptureBand, in: full) }
                }
                ctx.draw(words, in: full)
                let url = out.appendingPathComponent("\(name)_\(version.rawValue).png")
                try NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: url)
            }
        }
    }

    @LibraryActor
    static func loadPassage(_ url: URL) throws -> [(Int, String)] {
        let p = try TypedDocument<Presentation>(data: Data(contentsOf: url)).value
        let objects = p.slides.flatMap { $0.objects }.filter { $0.objectKind == .text }
        let text = (objects.first { $0.name == "Verse" } ?? objects.first)?.text ?? ""
        // "³ Then he said… ⁴ I myself…": superscript verse numbers.
        let digits: [Character: Int] = ["⁰": 0, "¹": 1, "²": 2, "³": 3, "⁴": 4, "⁵": 5, "⁶": 6, "⁷": 7, "⁸": 8, "⁹": 9]
        var verses: [(Int, String)] = []
        var number: Int?
        var words = ""
        for c in text {
            if let d = digits[c] {
                if let n = number, !words.trimmingCharacters(in: .whitespaces).isEmpty {
                    verses.append((n, words.trimmingCharacters(in: .whitespaces))); words = ""; number = d
                } else { number = (number ?? 0) * 10 + d }
            } else { words.append(c) }
        }
        if let n = number { verses.append((n, words.trimmingCharacters(in: .whitespaces))) }
        return verses
    }
}

private extension SceneColor {
    func withAlpha(_ a: Double) -> SceneColor { SceneColor(red: red, green: green, blue: blue, alpha: a) }
}
