import Foundation
import Testing
@testable import PresenterCore

@Suite struct PresentationActionsTests {
    private func action(_ kind: SlideActionKind, _ fill: (inout SlideAction) -> Void = { _ in }) -> SlideAction {
        var action = SlideAction(id: UUID().uuidString, kind: kind)
        fill(&action)
        return action
    }

    private func deck(_ slides: [Slide]) -> Presentation {
        Presentation(id: "p", name: "Message", presentationKind: .deck, themeId: "", slides: slides)
    }

    @Test func eachKindLandsInItsGroup() {
        #expect(PresentationActions.category(of: action(.setStageMode)) == .stage)
        #expect(PresentationActions.category(of: action(.setConfidenceLayout)) == .stage)
        #expect(PresentationActions.category(of: action(.setStreamMode)) == .livestream)
        for kind in [SlideActionKind.timerStart, .timerPause, .timerReset, .timerConfigure] {
            #expect(PresentationActions.category(of: action(kind)) == .timers)
        }
        #expect(PresentationActions.category(of: action(.midiOut) { $0.midiDeviceId = PrismScenes.deviceID }) == .lighting)
        #expect(PresentationActions.category(of: action(.midiOut)) == .other)
        #expect(PresentationActions.category(of: action(.clearAll)) == .other)
    }

    @Test func everyKindHasAGroup() {
        // A new kind added to the schema still shows up in the panel.
        for kind in SlideActionKind.allCases {
            _ = PresentationActions.category(of: action(kind))
        }
    }

    @Test func onlySlidesThatDoSomethingAreListedInOrder() {
        var timerSlide = Slide(id: "a", name: "Welcome", objects: [])
        timerSlide.actions = [action(.timerReset), action(.timerStart)]
        let plain = Slide(id: "b", name: "Point 1", objects: [])
        var stageSlide = Slide(id: "c", name: "Prayer", objects: [])
        stageSlide.stageLayoutId = "layout"
        var empty = Slide(id: "d", name: "Blank", objects: [])
        empty.stageLayoutId = ""
        empty.actions = []
        let summaries = PresentationActions.summaries(of: deck([timerSlide, plain, stageSlide, empty]))
        #expect(summaries.map(\.slideID) == ["a", "c"])
        #expect(summaries.map(\.index) == [0, 2])
        #expect(summaries[0].categories == [.timers])
        #expect(summaries[1].categories == [.stage])
        #expect(PresentationActions.count(in: deck([timerSlide, plain, stageSlide, empty])) == 3)
    }

    @Test func aCameraPresetAndALowerThirdCount() {
        var slide = CameraSlides.slide(.init(inputID: "camera-10.1.2.41", preset: 5), camera: "Camera 2")
        slide.streamDesign = StreamDesign(category: "", mode: .design)
        let live = CameraSlides.slide(.init(inputID: "camera-10.1.2.40"), camera: "Camera 1")
        let presentation = deck([slide, live])
        let summaries = PresentationActions.summaries(of: presentation)
        #expect(summaries.map(\.slideID) == [slide.id])
        #expect(summaries[0].cameraMoves.map(\.preset) == [5])
        #expect(summaries[0].categories == [.cameras, .livestream])
        #expect(PresentationActions.counts(in: presentation) == [.cameras: 1, .livestream: 1])
    }

    @Test func retiredActionsAreFound() {
        var slide = Slide(id: "a", name: "Old", objects: [])
        slide.actions = [action(.fireOverlay), action(.clearAll)]
        let summary = PresentationActions.summary(of: slide, at: 0)
        #expect(summary.retired.map(\.kind) == [.fireOverlay])
        #expect(summary.count == 2)
    }

    @Test func theHoverSummaryGroupsInFilterOrder() {
        var first = Slide(id: "a", name: "Welcome", objects: [])
        first.actions = [action(.timerStart), action(.midiOut) { $0.midiDeviceId = PrismScenes.deviceID }]
        first.stageLayoutId = "layout"
        var camera = CameraSlides.slide(.init(inputID: "camera-10.1.2.41", preset: 5), camera: "Camera 2")
        camera.streamDesign = StreamDesign(category: "", mode: .clear)
        let groups = PresentationActions.grouped(in: deck([first, Slide(id: "b", name: "Plain", objects: []), camera]))
        #expect(groups.map(\.category) == [.stage, .livestream, .timers, .lighting, .cameras])
        #expect(groups.first { $0.category == .stage }?.entries.map(\.slide) == [0])
        #expect(groups.first { $0.category == .cameras }?.entries.map(\.slide) == [2])
        #expect(groups.first { $0.category == .stage }?.entries.first?.entry == .stageLayout("layout"))
        // Every entry is listed once: the groups add up to the count.
        let total = groups.reduce(0) { $0 + $1.entries.count }
        #expect(total == PresentationActions.count(in: deck([first, camera])))
        #expect(PresentationActions.grouped(in: deck([])).isEmpty)
    }
}
