import Foundation
import Testing
@testable import PresenterCore

@Suite struct SermonDesignFolderTests {
    @Test func hopesSlideBackgroundsAreSortedBySlideType() {
        let picks = SermonDesignFolder.pick([
            "f/A-Scripture-Background.jpg", "f/B-Point-Background.jpg", "f/C-Point-Scripture-Background.jpg",
            "f/D-Scripture-Lower-Third.png", "f/E-Point-Lower-Third.png", "f/F-Point-Scripture-Lower-Third.png",
            "f/readme.md",
        ])
        #expect(picks.scriptureBackground == "f/A-Scripture-Background.jpg")
        #expect(picks.pointBackground == "f/B-Point-Background.jpg")
        #expect(picks.pointScriptureBackground == "f/C-Point-Scripture-Background.jpg")
        #expect(picks.scriptureBar == "f/D-Scripture-Lower-Third.png")
        #expect(picks.pointBar == "f/E-Point-Lower-Third.png")
        #expect(picks.pointScriptureBar == "f/F-Point-Scripture-Lower-Third.png")
        #expect(SermonDesignFolder.looksLikeDesignFiles(["a/bg-point.jpg", "a/bg-scripture.jpg", "a/bg-point-scripture.jpg"]))
        #expect(!SermonDesignFolder.looksLikeDesignFiles(["a/series art.jpg"]))
    }

    @Test func fontsByWeight() {
        let fonts = SermonDesignFolder.fonts(["Gotham-Book", "GothamBold", "GothamBlack"])
        #expect(fonts == SermonDesignFolder.Fonts(heading: "GothamBlack", bold: "GothamBold", body: "Gotham-Book"))
        #expect(SermonDesignFolder.fonts([]) == nil)
    }

    @Test func colorsFromTheDesignSystemTokens() {
        let css = """
        :root{
          --navy-900:#08111C; --navy-800:#0E1B2A; --navy-700:#17293C;
          --gold-600:#B58A46; --gold-500:#C99D58; --gold-400:#D6B277;
          --paper-50:#F7F4ED; --paper-200:#E9E6DE;
          --slide-verse:var(--paper-50);
          --slide-reference:var(--gold-500);
        }
        """
        let colors = SermonDesignFolder.colors(css: css)
        #expect(colors.accent == "#C99D58FF")
        #expect(colors.text == "#F7F4EDFF")
        let bare = SermonDesignFolder.colors(css: "--gold-400:#D6B277; --gold-500:#C99D58; --paper-50:#F7F4ED;")
        #expect(bare.accent == "#C99D58FF")
        #expect(bare.text == "#F7F4EDFF")
    }
}
