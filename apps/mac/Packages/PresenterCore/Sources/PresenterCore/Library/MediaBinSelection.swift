import Foundation

/// Which tiles are selected in the media bin, and how a click changes that:
/// as in the Finder, a click selects one, Command-click adds or removes one,
/// and Shift-click selects everything from the last one clicked to this.
public struct MediaBinSelection: Equatable, Sendable {
    public enum Click: Equatable, Sendable {
        case plain, toggle, extend
    }

    public private(set) var ids: Set<String> = []
    /// Where a Shift-click selects from.
    public private(set) var anchor: String?

    public init() {}

    public var isEmpty: Bool { ids.isEmpty }
    public var count: Int { ids.count }
    public func contains(_ id: String) -> Bool { ids.contains(id) }

    /// `order` is the tiles as shown, first to last.
    public mutating func click(_ id: String, _ click: Click, order: [String]) {
        switch click {
        case .plain:
            ids = [id]
            anchor = id
        case .toggle:
            if ids.remove(id) == nil {
                ids.insert(id)
                anchor = id
            } else if anchor == id {
                anchor = order.last { ids.contains($0) }
            }
        case .extend:
            guard let from = anchor.flatMap({ order.firstIndex(of: $0) }), let to = order.firstIndex(of: id) else {
                ids = [id]
                anchor = id
                return
            }
            ids = Set(order[min(from, to) ... max(from, to)])
        }
    }

    public mutating func selectAll(_ order: [String]) {
        ids = Set(order)
        if anchor.map(ids.contains) != true { anchor = order.first }
    }

    public mutating func clear() {
        ids = []
        anchor = nil
    }

    /// Drops what's no longer shown (deleted, moved, or searched away), so
    /// Delete never reaches a tile nobody can see.
    public mutating func keep(only order: [String]) {
        let shown = Set(order)
        if !ids.isSubset(of: shown) { ids.formIntersection(shown) }
        if let anchor, !shown.contains(anchor) { self.anchor = nil }
    }

    /// What dragging, deleting or right-clicking a tile acts on: the whole
    /// selection when the tile is in it, just the tile when it isn't. In the
    /// order shown.
    public func targets(of id: String, order: [String]) -> [String] {
        ids.contains(id) && ids.count > 1 ? order.filter(ids.contains) : [id]
    }

    public func ordered(_ order: [String]) -> [String] {
        order.filter(ids.contains)
    }
}
