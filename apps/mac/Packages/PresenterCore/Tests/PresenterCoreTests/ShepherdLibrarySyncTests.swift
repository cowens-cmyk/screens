import Foundation
import Testing
@testable import PresenterCore

@Suite struct ShepherdLibrarySyncTests {
    let chart = """
        {title: Test Song}
        {key: G}

        {comment: Verse 1}
        [1]Amazing grace how [4]sweet the sound
        That [1]saved a wretch like [5]me

        {comment: Chorus}
        [4]My chains are [1]gone
        I've been set [5]free
        """

    func song(id: String = "s1", title: String = "Test Song", ccli: String? = "123", sequence: [String] = ["Verse 1", "Chorus", "Chorus"],
              updated: Date = .distantPast, chart: String? = nil) -> ShepherdClient.SongDetail {
        ShepherdClient.SongDetail(
            id: id, title: title, ccliNumber: ccli, defaultKey: "G",
            arrangements: [ShepherdClient.SongArrangement(id: "a-\(id)", name: "Default", sequence: sequence, chordChart: chart ?? self.chart)],
            updatedAt: updated, defaultArrangementId: "a-\(id)")
    }

    @Test func aSongOnShepherdTwiceIsImportedOnce() {
        let a = song(id: "a", updated: Date(timeIntervalSince1970: 1)), b = song(id: "b", updated: Date(timeIntervalSince1970: 2))
        let other = song(id: "c", title: "Other", ccli: "999")
        // The one the library follows wins, even if older.
        let linked = ShepherdLibrarySync.distinct([a, b, other], linked: ["a"])
        #expect(linked.songs.map(\.id) == ["a", "c"])
        #expect(linked.copies.map(\.copy.id) == ["b"])
        // Else the newest.
        #expect(ShepherdLibrarySync.distinct([a, b], linked: []).songs.map(\.id) == ["b"])
        // No CCLI number: never taken for a copy.
        #expect(ShepherdLibrarySync.distinct([song(id: "x", ccli: nil), song(id: "y", ccli: nil)], linked: []).songs.count == 2)
    }

    @Test func aNewSongIsCreatedInShepherdsOrder() throws {
        let s = song()
        let made = try #require(ShepherdSongImport.presentation(song: s, arrangement: s.arrangements.first))
        #expect(ShepherdLibrarySync.action(for: nil, chart: made) == .create)
        #expect(ShepherdLibrarySync.orderNames(made) == ["Intro", "Verse 1", "Chorus", "Chorus"], "opening on a blank, as imports do")
    }

    @Test func aRebuildPlaysShepherdsOrderWithTheChartsChords() throws {
        let s = song()
        let made = try #require(ShepherdSongImport.presentation(song: s, arrangement: s.arrangements.first))
        // The library's copy: another order as its default, a hand-set chord.
        var old = made
        let mine = Arrangement(id: "mine", name: "Mine", sectionIds: [old.sections!.last!.id])
        old.arrangements = (old.arrangements ?? []) + [mine]
        old.defaultArrangementId = "mine"
        old.chordEdits = [ChordLineEdit(section: "Verse 1", text: "Amazing grace how sweet the sound", occurrence: 0, chords: [])]
        let first = try #require(old.slides.firstIndex { $0.objects.contains { $0.objectKind == .text && !$0.text.isEmpty } })
        let object = try #require(old.slides[first].objects.firstIndex { $0.objectKind == .text })
        old.slides[first].objects[object].chords = []
        #expect(ShepherdLibrarySync.action(for: old, chart: made) == .rebuild)
        let rebuilt = ShepherdLibrarySync.rebuilt(old, with: made)
        #expect(ShepherdLibrarySync.orderNames(rebuilt) == ["Intro", "Verse 1", "Chorus", "Chorus"])
        #expect(rebuilt.arrangements?.contains { $0.id == "mine" } == true, "the operator's order stays")
        #expect(rebuilt.chordEdits == nil || rebuilt.chordEdits!.isEmpty)
        #expect(ShepherdChordMatch.matching(rebuilt, to: made).changedLines == 0)
        #expect(rebuilt.shepherdImportHash == ShepherdSongImport.fingerprint(rebuilt), "plan sync keeps following the chart")
    }

    @Test func aSongWithAVerseTheChartLeavesOutKeepsItsWords() throws {
        let s = song()
        let made = try #require(ShepherdSongImport.presentation(song: s, arrangement: s.arrangements.first))
        var mine = made
        let first = try #require(mine.slides.firstIndex { $0.objects.contains { $0.objectKind == .text && !$0.text.isEmpty } })
        var extra = mine.slides[first]
        let object = try #require(extra.objects.firstIndex { $0.objectKind == .text })
        extra.id = "extra"
        extra.objects[object].text = "Through many dangers toils and snares\nI have already come"
        extra.objects[object].chords = []
        mine.slides.append(extra)
        guard case .keepWords(let words) = ShepherdLibrarySync.action(for: mine, chart: made) else {
            Issue.record("expected keepWords"); return
        }
        #expect(words.contains("dangers"))
        let kept = ShepherdLibrarySync.keepingWords(mine, chart: made, chartHash: "h", song: s, arrangement: s.arrangements.first)
        #expect(kept.presentation.slides.contains { $0.id == "extra" }, "its words stay")
        #expect(kept.presentation.shepherdImportHash == nil, "plan sync won't replace them")
        #expect(kept.presentation.shepherdSongId == "s1")
    }

    @Test func wordsFromAnEarlierChartFollowTheChart() throws {
        // Built from a chart whose band directions were read as lyrics, and
        // never edited in Screens: those words go, it isn't "kept".
        let s = song()
        let made = try #require(ShepherdSongImport.presentation(song: s, arrangement: s.arrangements.first))
        var old = made
        let first = try #require(old.slides.firstIndex { $0.objects.contains { $0.objectKind == .text && !$0.text.isEmpty } })
        var cue = old.slides[first]
        let object = try #require(cue.objects.firstIndex { $0.objectKind == .text })
        cue.id = "cue"
        cue.objects[object].text = "Strings vamp swell into Instrumental"
        cue.objects[object].chords = []
        old.slides.append(cue)
        old.shepherdChartHash = "older"
        old.shepherdImportHash = ShepherdSongImport.fingerprint(old)
        #expect(ShepherdLibrarySync.action(for: old, chart: made) == .rebuild)
        let rebuilt = ShepherdLibrarySync.rebuilt(old, with: made)
        #expect(ShepherdLibrarySync.wordsOnlyIn(rebuilt, notIn: made).isEmpty)
    }

    @Test func matchingPrefersTheLinkAndNeverTakesAnotherSongsCopy() throws {
        let s = song()
        var linked = try #require(ShepherdSongImport.presentation(song: s, arrangement: s.arrangements.first))
        linked.id = "linked"
        var sameTitle = linked
        sameTitle.id = "other"
        sameTitle.shepherdSongId = "s2"
        #expect(ShepherdLibrarySync.match(s, in: [sameTitle, linked], shepherdIDs: ["s1", "s2"], taken: [])?.id == "linked")
        // A same-titled song linked to another song still on Shepherd isn't this one.
        #expect(ShepherdLibrarySync.match(s, in: [sameTitle], shepherdIDs: ["s1", "s2"], taken: []) == nil)
        #expect(ShepherdLibrarySync.match(s, in: [sameTitle], shepherdIDs: ["s1"], taken: [])?.id == "other")
    }
}
