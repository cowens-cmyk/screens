import Testing

@testable import PresenterCore

/// The slide on the screens keeps its place while the song's order changes
/// around it. Every single change to orders that repeat sections is tried
/// with each block live, against the block's own tag.
struct LiveOccurrenceTests {

    private struct Block: Equatable { let tag: Int; let section: String }

    private static let slides = ["v1": ["v1a", "v1b"], "c": ["ca", "cb", "cc"], "v2": ["v2a"], "b": ["ba", "bb"], "e": []]

    private func ids(_ order: [Block]) -> [String] { order.flatMap { Self.slides[$0.section] ?? [] } }

    private func start(of tag: Int, in order: [Block]) -> Int? {
        order.firstIndex { $0.tag == tag }.map { ids(Array(order[..<$0])).count }
    }

    /// Where the live slide is and what comes after it must be as if its own
    /// block had been followed.
    private func check(_ before: [Block], _ after: [Block], skipping: Int? = nil) {
        let old = ids(before), new = ids(after)
        for block in before where block.tag != skipping {
            guard let was = start(of: block.tag, in: before), let now = start(of: block.tag, in: after) else { continue }
            for offset in (Self.slides[block.section] ?? []).indices {
                let found = LiveOccurrence.follow(slideID: old[was + offset], from: was + offset, in: old, to: new)
                #expect(found != nil)
                guard let found else { continue }
                #expect(new[found] == old[was + offset])
                #expect(Array(new[found...]) == Array(new[(now + offset)...]),
                        "\(before.map(\.section)) → \(after.map(\.section)), live \(block.tag)+\(offset)")
            }
        }
    }

    private static let orders = [
        ["v1", "c", "v2", "c", "b", "c"], ["c", "v1", "c", "v2", "c", "c"], ["v1", "e", "c", "b", "v2"],
        ["v1", "v2", "b"], ["c", "b", "c", "b", "c"],
    ]

    @Test(arguments: orders)
    func oneSectionTakenOut(_ sections: [String]) {
        let before = sections.enumerated().map { Block(tag: $0.offset, section: $0.element) }
        for index in before.indices {
            var after = before
            after.remove(at: index)
            check(before, after)
            // And ⌘Z. A section put back right before its live twin is the
            // same to look at as the live one sung again after itself, and
            // reads as that.
            let twin = before.indices.contains(index + 1) && before[index + 1].section == before[index].section
            check(after, before, skipping: twin ? before[index + 1].tag : nil)
        }
    }

    @Test func takenOutEarlierChorus() {
        let old = ["v1", "chorus", "v2", "chorus", "bridge", "chorus"]
        let new = ["v1", "v2", "chorus", "bridge", "chorus"]
        #expect(LiveOccurrence.follow(slideID: "chorus", from: 3, in: old, to: new) == 2)
        #expect(LiveOccurrence.follow(slideID: "chorus", from: 5, in: old, to: new) == 4)
        #expect(LiveOccurrence.follow(slideID: "bridge", from: 4, in: old, to: new) == 3)
        #expect(LiveOccurrence.follow(slideID: "v1", from: 0, in: old, to: new) == 0)
    }

    @Test func movedSection() {
        let old = ["a1", "a2", "b1", "c1", "c2", "d1"]
        let new = ["b1", "c1", "c2", "a1", "a2", "d1"]
        #expect(LiveOccurrence.follow(slideID: "a2", from: 1, in: old, to: new) == 4)
        #expect(LiveOccurrence.follow(slideID: "c1", from: 3, in: old, to: new) == 1)
        #expect(LiveOccurrence.follow(slideID: "d1", from: 5, in: old, to: new) == 5)
        #expect(LiveOccurrence.follow(slideID: "a2", from: 4, in: new, to: old) == 1)
    }

    @Test func movedPastRepeats() {
        // The bridge dragged ahead of the first chorus: the live second chorus is still the second.
        let old = ["v1", "c", "v2", "c", "b", "c"]
        let new = ["v1", "b", "c", "v2", "c", "c"]
        #expect(LiveOccurrence.follow(slideID: "c", from: 3, in: old, to: new) == 4)
        #expect(LiveOccurrence.follow(slideID: "c", from: 1, in: old, to: new) == 2)
        #expect(LiveOccurrence.follow(slideID: "b", from: 4, in: old, to: new) == 1)
    }

    @Test func liveSlideGoneOrOrderReplaced() {
        #expect(LiveOccurrence.follow(slideID: "x", from: 1, in: ["a", "x", "b"], to: ["a", "b"]) == nil)
        #expect(LiveOccurrence.follow(slideID: "x", from: 1, in: ["a", "b"], to: ["a", "b", "x"]) == 2)
        #expect(LiveOccurrence.follow(slideID: "c", from: 9, in: [], to: ["a", "c"]) == 1)
        #expect(LiveOccurrence.follow(slideID: "c", from: 1, in: ["a", "c"], to: ["a", "c"]) == 1)
    }
}
