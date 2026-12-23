import Foundation

/// Where the slide on the screens sits after its presentation changed under
/// it. The auto-advance loop counts from the live slide's place in the run
/// of slides; when slides are added or taken out ahead of it, that place has
/// to follow the slide, or the loop skips one or shows one twice.
public enum LiveOccurrence {
    /// The live slide's new place: where it appears in `ids`, the nearest to
    /// where it was when it appears more than once (an arrangement repeats a
    /// chorus). Nil when it's no longer there.
    public static func follow(slideID: String, from occurrence: Int?, in ids: [String]) -> Int? {
        let places = ids.indices.filter { ids[$0] == slideID }
        guard let first = places.first else { return nil }
        guard let occurrence else { return first }
        return places.min { abs($0 - occurrence) < abs($1 - occurrence) } ?? first
    }

    /// The same with the run of slides as it was, `old`, which tells one
    /// chorus from another: what sits before the first difference stays, what
    /// sits after the last moves with the end, and a stretch dragged past
    /// another is followed to where it went. Anything else is the nearest.
    public static func follow(slideID: String, from occurrence: Int, in old: [String], to new: [String]) -> Int? {
        guard old != new else { return new.indices.contains(occurrence) ? occurrence : nil }
        guard old.indices.contains(occurrence), old[occurrence] == slideID else {
            return follow(slideID: slideID, from: occurrence, in: new)
        }
        let shorter = min(old.count, new.count)
        var head = 0
        while head < shorter, old[head] == new[head] { head += 1 }
        if occurrence < head { return occurrence }
        var tail = 0
        while tail < shorter - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
        // Counted to the end of the shorter one here: slides that repeat can
        // belong to the head and the tail alike.
        var reach = tail
        while reach < shorter, old[old.count - 1 - reach] == new[new.count - 1 - reach] { reach += 1 }
        if occurrence >= old.count - reach { return occurrence + new.count - old.count }
        if old.count == new.count {
            let before = old[head ..< old.count - tail], after = new[head ..< new.count - tail]
            for shift in 1 ..< max(before.count, 1)
            where before.dropFirst(shift).elementsEqual(after.prefix(before.count - shift))
                && before.prefix(shift).elementsEqual(after.suffix(shift)) {
                return head + (occurrence - head - shift + before.count) % before.count
            }
        }
        return follow(slideID: slideID, from: occurrence, in: new)
    }
}
