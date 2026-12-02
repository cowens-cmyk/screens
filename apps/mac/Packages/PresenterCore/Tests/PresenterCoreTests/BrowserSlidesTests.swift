import Foundation
import Testing
@testable import PresenterCore

struct BrowserSlidesTests {
    @Test func addressesAreMadeOpenable() {
        #expect(BrowserSlides.normalized("kahoot.it") == "https://kahoot.it")
        #expect(BrowserSlides.normalized(" https://blooket.com/play ") == "https://blooket.com/play")
        #expect(BrowserSlides.normalized("  ") == nil)
        #expect(!BrowserSlides.isReady(BrowserSource(url: "")))
        #expect(BrowserSlides.isReady(BrowserSource(url: "kahoot.it")))
        #expect(BrowserSlides.isReady(BrowserSource(mirrorBundleId: "com.google.Chrome")))
    }

    @Test func theGameDeckGetsItsBrowserSlideOnce() throws {
        let background = Slide(id: "bg", name: "HS Background", objects: [])
        let empty = Presentation(id: "g", name: "Game", presentationKind: .deck, themeId: "", slides: [])
        let made = try #require(BrowserSlides.addingBrowserSlide(to: empty, firstSlide: background))
        #expect(made.slides.map(\.name) == ["HS Background", "Browser"])
        #expect(made.slides[0].id != "bg", "a copy, not the other deck's slide")
        #expect(made.slides[1].unthemed == true)
        #expect(BrowserSlides.addingBrowserSlide(to: made, firstSlide: background) == nil)
    }

    @Test func aBrowserOnlyDeckGetsTheBackgroundInFront() throws {
        let background = Slide(id: "bg", name: "HS Background", objects: [])
        let early = Presentation(id: "g", name: "Game", presentationKind: .deck, themeId: "",
                                 slides: [BrowserSlides.newSlide(id: "b")])
        #expect(BrowserSlides.addingBrowserSlide(to: early, firstSlide: nil) == nil)
        let fixed = try #require(BrowserSlides.addingBrowserSlide(to: early, firstSlide: background))
        #expect(fixed.slides.map(\.name) == ["HS Background", "Browser"])
        #expect(fixed.slides[1].id == "b")
    }
}
