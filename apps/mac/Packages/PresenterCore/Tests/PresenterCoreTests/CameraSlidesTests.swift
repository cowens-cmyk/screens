import Foundation
import Testing
@testable import PresenterCore

@Suite struct CameraSlidesTests {
    private let baptism = CameraSlides.Shot(inputID: "camera-10.1.2.41", preset: 5)

    @Test func aCameraSlideIsTheCameraEdgeToEdge() throws {
        let slide = CameraSlides.slide(baptism, camera: "Camera 2")
        #expect(slide.name == "CAMERA 2 \u{B7} PRESET 5")
        let picture = try #require(slide.objects.first)
        #expect(slide.objects.count == 1)
        #expect(picture.x == 0 && picture.y == 0 && picture.width == 1920 && picture.height == 1080)
        #expect(picture.fill?.fillKind == .media)
        #expect(CameraSlides.shots(on: slide) == [baptism])
        #expect(CameraSlides.moves(on: slide) == [baptism])
    }

    @Test func withNoPresetNothingMoves() {
        let slide = CameraSlides.slide(.init(inputID: "c"), camera: "Camera 1")
        #expect(slide.name == "CAMERA 1")
        #expect(CameraSlides.moves(on: slide).isEmpty)
        #expect(CameraSlides.shots(on: Slide(id: "s", name: "", objects: [])).isEmpty)
    }

    @Test func eachCameraMovesOnce() {
        var slide = CameraSlides.slide(baptism, camera: "Camera 2")
        slide.objects += CameraSlides.slide(.init(inputID: "camera-10.1.2.41", preset: 7), camera: "Camera 2").objects
        slide.objects += CameraSlides.slide(.init(inputID: "camera-10.1.2.40", preset: 1), camera: "Camera 1").objects
        #expect(CameraSlides.moves(on: slide).map(\.preset) == [5, 1])
    }

    @Test func changingTheCameraRenamesOnlyASlideNamedForIt() {
        let slide = CameraSlides.slide(baptism, camera: "Camera 2")
        let one = CameraSlides.Shot(inputID: "camera-10.1.2.40")
        let moved = CameraSlides.setting(one, camera: "Camera 1", oldCamera: "Camera 2", on: slide)
        #expect(moved.name == "CAMERA 1")
        #expect(CameraSlides.shots(on: moved) == [one])
        var named = slide
        named.name = "Baptism"
        #expect(CameraSlides.setting(one, camera: "Camera 1", oldCamera: "Camera 2", on: named).name == "Baptism")
    }

    @Test func thePresetIsKeptWithTheSlide() throws {
        let data = try JSONEncoder().encode(CameraSlides.slide(baptism, camera: "Camera 2"))
        #expect(CameraSlides.shots(on: try JSONDecoder().decode(Slide.self, from: data)) == [baptism])
    }

    @Test func theTileSaysWhichCamera() {
        let slide = NewSlideChoice.camera(baptism, name: "Camera 2").slide(sectionId: "s", deckThemeId: "t")
        #expect(slide.sectionId == "s")
        let deck = Presentation(
            id: "p", name: "Baptisms", presentationKind: .deck, themeId: "t", slides: [slide],
            canvasWidth: 1920, canvasHeight: 1080)
        #expect(SlideLabels.label(for: slide, at: 0, in: deck).title == "CAMERA 2 \u{B7} PRESET 5")
    }
}
