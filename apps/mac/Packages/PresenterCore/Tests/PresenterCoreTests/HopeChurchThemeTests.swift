import Foundation
import Testing
@testable import PresenterCore

@Suite struct HopeChurchThemeTests {
    let art = HopeChurchTheme.Art(wallBackground: "wall", sideTVBackground: "tv", scriptureBar: "bar-s", pointBar: "bar-p")

    /// Every message design three ways, routed like any series.
    @Test func hasAllThreeVersionsOfEachMessageDesign() {
        let theme = HopeChurchTheme.make(art, id: "hope")
        let names = Set((theme.slides ?? []).map(\.name))
        for category in [SermonSeriesTheme.pointCategory, SermonSeriesTheme.scriptureCategory, SermonSeriesTheme.pointScriptureCategory] {
            #expect(names.contains(category))
            #expect(names.contains("\(category) (Lower Third)"))
            #expect(SermonSideTVs.design(for: category, in: theme) != nil)
        }
        #expect(SermonSideTVs.design(for: SermonSeriesTheme.titleCategory, in: theme) != nil)
        #expect(SermonSideTVs.missing(in: theme) == nil)
        #expect(SermonSeriesTheme.isSeries(theme))
        #expect(HopeChurchTheme.isHope(theme))
        #expect(theme.streamDesigns?.first { $0.category == SermonSeriesTheme.titleCategory }?.mode == .clear)
        #expect(!SermonSeriesTheme.fullScreen(theme.slides ?? []).contains { SermonSideTVs.isSideTVs($0) })
    }

    /// The room's words sit on the left under the logo; the side TVs' are
    /// centered, larger, on the background without the logo.
    @Test func roomIsLeftAlignedAndSideTVsLargerAndCentered() {
        let theme = HopeChurchTheme.make(art, id: "hope")
        let room = ThemeCategories.match(SermonSeriesTheme.scriptureCategory, in: theme.slides ?? [])!
        let tv = SermonSideTVs.design(for: SermonSeriesTheme.scriptureCategory, in: theme)!
        #expect(room.objects.first?.fill?.mediaId == "wall")
        #expect(tv.objects.first?.fill?.mediaId == "tv")
        let roomVerse = room.objects.first { $0.name == "Verse" }!
        let tvVerse = tv.objects.first { $0.name == "Verse" }!
        #expect(roomVerse.textStyle?.horizontalAlignment == .left)
        #expect(tvVerse.textStyle?.horizontalAlignment == .center)
        #expect(tvVerse.textStyle!.fontSize! > roomVerse.textStyle!.fontSize! * 1.3)
        // The bottom 15% of the room's slides stays clear.
        for category in [SermonSeriesTheme.pointCategory, SermonSeriesTheme.scriptureCategory, SermonSeriesTheme.pointScriptureCategory] {
            let design = (theme.slides ?? []).first { $0.name == category && $0.folder == nil }!
            #expect(design.objects.filter { $0.objectKind == .text }.allSatisfy { ($0.y ?? 0) + ($0.height ?? 0) <= 918 }, "\(category)")
        }
        // The lower thirds sit on their bars.
        let lower = (theme.slides ?? []).first { $0.name == "\(SermonSeriesTheme.pointCategory) (Lower Third)" }!
        #expect(lower.objects.first?.fill?.mediaId == "bar-p")
    }

    @Test func artFilesComeWithTheApp() {
        #expect(HopeChurchTheme.artFiles.count == 4)
        #expect(HopeChurchTheme.isCurrentArt("Hope-Wall-Background-2"))
        #expect(HopeChurchTheme.isCurrentArt("Hope-Wall-Background-2.jpg"))
        #expect(!HopeChurchTheme.isCurrentArt("Hope-Wall-Background"))
    }

    /// A theme made with older art takes new art in place: same id and
    /// designs, every picture swapped.
    @Test func newArtReplacesTheOldInPlace() {
        let theme = HopeChurchTheme.make(art, id: "hope")
        #expect(HopeChurchTheme.art(in: theme) == art)
        let fresh = HopeChurchTheme.Art(wallBackground: "wall2", sideTVBackground: "tv2", scriptureBar: "bar-s2", pointBar: "bar-p2")
        let swapped = HopeChurchTheme.replacingArt(in: theme, with: fresh)
        #expect(swapped.id == "hope")
        #expect(swapped.slides?.map(\.id) == theme.slides?.map(\.id))
        #expect(HopeChurchTheme.art(in: swapped) == fresh)
        let old: Set<String> = ["wall", "tv", "bar-s", "bar-p"]
        let used = (swapped.slides ?? []).flatMap(\.objects).compactMap { $0.fill?.mediaId }
        #expect(!used.contains { old.contains($0) })
    }
}
