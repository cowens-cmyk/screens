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

    @Test func sidekickShowsOnlyItsAudienceDisplay() {
        let id = BrowserSlides.sidekickBundleID
        let control = (title: "Sidekick Pro", onScreen: true)
        let display = (title: "Sidekick - Display", onScreen: false)
        #expect(BrowserSlides.pickWindow(bundleID: id, title: "Sidekick - Display", windows: [control, display]) == 1)
        #expect(BrowserSlides.pickWindow(bundleID: id, title: nil, windows: [control]) == nil,
                "never the control window on the LED wall")
        #expect(BrowserSlides.pickWindow(bundleID: id, title: nil,
                                         windows: [control, (title: "Sidekick - Stage Display", onScreen: true)]) == nil)
        let slide = BrowserSlides.newSidekickSlide(id: "s")
        #expect(BrowserSlides.isSidekick(slide.browser) && BrowserSlides.isReady(slide.browser))
        #expect(slide.unthemed == true && slide.browser?.cropTop == nil)
        // Browsers keep choosing by title, then the window on screen.
        let chrome = "com.google.Chrome"
        #expect(BrowserSlides.pickWindow(bundleID: chrome, title: "kahoot",
                                         windows: [(title: "Gmail", onScreen: true), (title: "Kahoot!", onScreen: false)]) == 1)
        #expect(BrowserSlides.pickWindow(bundleID: chrome, title: "x",
                                         windows: [(title: "a", onScreen: false), (title: "b", onScreen: true)]) == 1)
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
