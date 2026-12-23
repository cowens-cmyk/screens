import Foundation
import Testing

@testable import PresenterCore

private let order = ["a", "b", "c", "d", "e"]

@Test func oneTileDragsAsItsPlainIdAndSeveralAsAGroup() {
    #expect(MediaDrag.payload(for: []) == nil)
    #expect(MediaDrag.payload(for: ["a"]) == "a", "every older drop target reads a plain id")
    #expect(MediaDrag.payload(for: ["a", "a"]) == "a")
    let group = MediaDrag.payload(for: ["b", "a", "b", "c"])
    #expect(group == "mxumedia::b\na\nc")
    #expect(MediaDrag.isGroup(group))
    #expect(!MediaDrag.isGroup("a"))
    #expect(!MediaDrag.isGroup(nil))
    #expect(MediaDrag.group(in: group ?? "") == ["b", "a", "c"])
    #expect(MediaDrag.group(in: "a") == nil)
}

@Test func aDragsIdsAreReadBackAndOtherDragsComeThroughUnchanged() {
    #expect(MediaDrag.ids(in: "a") == ["a"])
    #expect(MediaDrag.ids(in: "mxumedia::a\nb") == ["a", "b"])
    #expect(MediaDrag.ids(in: "mxuslide::x::y") == ["mxuslide::x::y"])
    #expect(MediaDrag.ids(in: "") == [])
    #expect(MediaDrag.ids(in: "mxumedia::") == [])
    #expect(MediaDrag.group(in: "mxumedia::\n\n") == nil)
}

@Test func tooManyTilesDontDrag() {
    let ids = (0...MediaDrag.most).map(String.init)
    #expect(MediaDrag.payload(for: ids) == nil)
    let payload = MediaDrag.payload(for: Array(ids.dropLast())) ?? ""
    #expect(MediaDrag.ids(in: payload).count == MediaDrag.most)
}

@Test func clicksSelectAsTheyDoInTheFinder() {
    var selection = MediaBinSelection()
    selection.click("b", .plain, order: order)
    #expect(selection.ids == ["b"])
    selection.click("d", .toggle, order: order)
    #expect(selection.ids == ["b", "d"])
    selection.click("b", .toggle, order: order)
    #expect(selection.ids == ["d"])
    selection.click("b", .extend, order: order)
    #expect(selection.ids == ["b", "c", "d"], "a range goes either way from the last one clicked")
    selection.click("e", .extend, order: order)
    #expect(selection.ids == ["d", "e"], "a second Shift-click reaches from the same place")
    selection.click("a", .plain, order: order)
    #expect(selection.ids == ["a"])
}

@Test func aShiftClickWithNothingToReachFromSelectsOne() {
    var selection = MediaBinSelection()
    selection.click("c", .extend, order: order)
    #expect(selection.ids == ["c"])
    selection.click("e", .extend, order: order)
    #expect(selection.ids == ["c", "d", "e"])
}

@Test func takingOutTheLastClickedLeavesSomewhereToReachFrom() {
    var selection = MediaBinSelection()
    selection.click("a", .plain, order: order)
    selection.click("c", .toggle, order: order)
    selection.click("c", .toggle, order: order)
    #expect(selection.anchor == "a")
    selection.click("a", .toggle, order: order)
    #expect(selection.isEmpty)
    #expect(selection.anchor == nil)
}

@Test func selectAllAndClear() {
    var selection = MediaBinSelection()
    selection.selectAll(order)
    #expect(selection.count == 5)
    selection.clear()
    #expect(selection.isEmpty)
    selection.selectAll([])
    #expect(selection.isEmpty)
    #expect(selection.anchor == nil)
}

@Test func whatIsNoLongerShownIsNoLongerSelected() {
    var selection = MediaBinSelection()
    selection.click("b", .plain, order: order)
    selection.click("d", .toggle, order: order)
    selection.keep(only: ["a", "b", "c"])
    #expect(selection.ids == ["b"])
    #expect(selection.anchor == nil)
}

@Test func aTileInTheSelectionBringsTheRestAlong() {
    var selection = MediaBinSelection()
    selection.click("d", .plain, order: order)
    #expect(selection.targets(of: "d", order: order) == ["d"])
    selection.click("a", .toggle, order: order)
    #expect(selection.targets(of: "d", order: order) == ["a", "d"], "in the order shown")
    #expect(selection.targets(of: "b", order: order) == ["b"], "a tile outside the selection goes alone")
    #expect(selection.ordered(order) == ["a", "d"])
}
