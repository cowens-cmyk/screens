import Foundation
import Testing
@testable import PresenterCore

@Suite struct SermonSideTVsTests {
    let files = SermonDesignFiles(
        name: "God's Promise", scriptureBackground: "bg-s", pointBackground: "bg-p", pointScriptureBackground: "bg-ps",
        scriptureBar: "bar-s", pointBar: "bar-p", pointScriptureBar: "bar-ps")

    @Test func aDesignSystemSeriesHasAllThreeVersionsOfEachMessageDesign() {
        let theme = SermonDesignSystemTheme.make(files, id: "t")
        let names = Set((theme.slides ?? []).map(\.name))
        for category in [SermonSeriesTheme.pointCategory, SermonSeriesTheme.scriptureCategory, SermonSeriesTheme.pointScriptureCategory] {
            #expect(names.contains(category))
            #expect(names.contains("\(category) (Lower Third)"))
            #expect(SermonSideTVs.design(for: category, in: theme) != nil)
        }
        #expect(SermonSideTVs.design(for: SermonSeriesTheme.titleCategory, in: theme) != nil)
        #expect(SermonSeriesTheme.isSeries(theme))
        // The livestream routes to the lower thirds; the title leaves the camera clear.
        #expect(theme.streamDesigns?.first { $0.category == SermonSeriesTheme.titleCategory }?.mode == .clear)
        #expect(theme.streamDesigns?.contains { $0.category == SermonSeriesTheme.scriptureCategory && $0.mode == .design } == true)
    }

    /// The room never picks a side TVs design for a slide.
    @Test func roomDesignsAreNeverTheSideTVsOnes() {
        let theme = SermonDesignSystemTheme.make(files, id: "t")
        let full = SermonSeriesTheme.fullScreen(theme.slides ?? [])
        #expect(!full.contains { SermonSideTVs.isSideTVs($0) })
        #expect(ThemeCategories.match(SermonSeriesTheme.scriptureCategory, in: theme.slides ?? [])?.folder == nil)
    }

    /// The reference sits in the same place on every scripture slide: it's
    /// the design's box, and each version has the series background behind.
    @Test func eachVersionHasItsBackgroundAndAFixedReference() {
        let theme = SermonDesignSystemTheme.make(files, id: "t")
        let room = ThemeCategories.match(SermonSeriesTheme.scriptureCategory, in: theme.slides ?? [])!
        let tv = SermonSideTVs.design(for: SermonSeriesTheme.scriptureCategory, in: theme)!
        let lower = (theme.slides ?? []).first { $0.name == "Bible (Lower Third)" }!
        #expect(room.objects.first?.fill?.mediaId == "bg-s")
        #expect(tv.objects.first?.fill?.mediaId == "bg-s")
        #expect(lower.objects.first?.fill?.mediaId == "bar-s")
        let roomRef = room.objects.first { $0.name == "Reference" }!
        let tvRef = tv.objects.first { $0.name == "Reference" }!
        #expect(roomRef.y == 78)
        #expect(tvRef.y == 150)
        // Larger on the side TVs.
        let roomVerse = room.objects.first { $0.name == "Verse" }!.textStyle!.fontSize!
        let tvVerse = tv.objects.first { $0.name == "Verse" }!.textStyle!.fontSize!
        #expect(tvVerse > roomVerse * 1.3)
        #expect(tv.objects.first { $0.name == "Verse" }!.textStyle!.horizontalAlignment == .center)
    }

    @Test func scopedSideTVsAnswersToTheCategory() {
        let theme = SermonDesignSystemTheme.make(files, id: "t")
        let scoped = SermonSideTVs.scoped(theme, category: SermonSeriesTheme.pointCategory)!
        #expect(scoped.slides?.count == 1)
        #expect(scoped.slides?.first?.name == SermonSeriesTheme.pointCategory)
        #expect(scoped.slides?.first?.objects.contains { $0.name == "Point" && $0.textStyle?.fontSize == 150 } == true)
        #expect(SermonSideTVs.scoped(theme, category: "Worship") == nil)
    }

    /// A series made before side TVs versions gets them when upgraded, made
    /// from its room designs; running it again changes nothing.
    @Test func anOlderSeriesGetsSideTVsVersions() {
        var old = SermonSeriesTheme.make(SermonSeriesStyle(name: "Old"), id: "old")
        old.slides = old.slides?.filter { !SermonSideTVs.isSideTVs($0) }
        let upgraded = SermonSeriesTheme.upgraded(old)
        let theme = try! #require(upgraded)
        for category in SermonSideTVs.categories {
            let twin = SermonSideTVs.design(for: category, in: theme)
            #expect(twin != nil, "\(category)")
            #expect(twin?.objects.filter { $0.objectKind == .text }.allSatisfy { $0.textStyle?.horizontalAlignment == .center } == true)
        }
        #expect(SermonSeriesTheme.upgraded(theme) == nil)
        // A fresh series already has them.
        let fresh = SermonSeriesTheme.make(SermonSeriesStyle(name: "New"), id: "new")
        #expect(SermonSideTVs.missing(in: fresh) == nil)
    }
}
