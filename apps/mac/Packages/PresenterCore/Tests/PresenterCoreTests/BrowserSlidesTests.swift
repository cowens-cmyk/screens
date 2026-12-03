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

    @Test func pagesZoomBothWaysAndWindowsOnlyIn() {
        let page = BrowserSource(url: "kahoot.it")
        #expect(BrowserSlides.zoom(page) == 1)
        #expect(BrowserSlides.steppedZoom(page, by: 1) == 1.1)
        #expect(BrowserSlides.steppedZoom(page, by: -1) == 0.9)
        #expect(BrowserSlides.steppedZoom(page, by: 0) == nil, "already 100%")
        #expect(BrowserSlides.steppedZoom(BrowserSource(url: "kahoot.it", zoom: 3), by: 1) == nil)
        #expect(BrowserSlides.steppedZoom(BrowserSource(url: "kahoot.it", zoom: 1.25), by: 0) == 1)
        let window = BrowserSlides.newSidekickSlide().browser
        #expect(BrowserSlides.steppedZoom(window, by: -1) == nil, "a window's picture can't zoom out")
        #expect(BrowserSlides.steppedZoom(window, by: 1) == 1.1)
        var zoomedWindow = window
        zoomedWindow?.zoom = 0.5
        #expect(BrowserSlides.zoom(zoomedWindow) == 1)
        #expect(BrowserSlides.sameExceptZoom(page, BrowserSource(url: "kahoot.it", zoom: 2)))
        #expect(!BrowserSlides.sameExceptZoom(page, BrowserSource(url: "blooket.com")))
    }

    @Test func anEnlargedWindowShowsItsMiddle() {
        let content = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        #expect(BrowserSlides.pictureRect(content: content, cropTop: 0, zoom: 1) == content)
        #expect(BrowserSlides.pictureRect(content: content, cropTop: 0, zoom: 2)
            == CGRect(x: 480, y: 270, width: 960, height: 540))
        #expect(BrowserSlides.pictureRect(content: content, cropTop: 80, zoom: 1)
            == CGRect(x: 0, y: 80, width: 1920, height: 1000))
        #expect(BrowserSlides.zoomScript(1.5).contains("\"1.50\""))
        #expect(BrowserSlides.zoomScript(1).contains("const z = \"\""))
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
