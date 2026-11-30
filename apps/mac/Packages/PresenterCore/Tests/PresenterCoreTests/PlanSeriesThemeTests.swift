import Testing
@testable import PresenterCore

@Suite struct PlanSeriesThemeTests {
    let themes: [(id: String, name: String)] = [("gp", "God\u{2019}s Promise"), ("tim", "1 Timothy"), ("hope", "Hope Church")]

    @Test func aSeriesUsesItsThemeByName() {
        #expect(PlanSeriesTheme.decide(series: "God's  promise", artURL: nil, current: nil, seriesThemes: themes, hopeID: "hope") == .use("gp"))
        #expect(PlanSeriesTheme.decide(series: "1 Timothy", artURL: "https://x/a.jpg", current: "", seriesThemes: themes, hopeID: "hope") == .use("tim"))
        #expect(PlanSeriesTheme.decide(series: "1 Timothy", artURL: nil, current: "tim", seriesThemes: themes, hopeID: "hope") == .keep)
    }

    @Test func aNewSeriesWithAGraphicIsBuilt() {
        #expect(PlanSeriesTheme.decide(series: "Advent", artURL: "https://shepherd/art.png", current: nil, seriesThemes: themes, hopeID: "hope")
            == .build(name: "Advent", artURL: "https://shepherd/art.png"))
        // On the Hope Church fallback until the graphic came: built then.
        #expect(PlanSeriesTheme.decide(series: "Advent", artURL: "https://shepherd/art.png", current: "hope", seriesThemes: themes, hopeID: "hope")
            == .build(name: "Advent", artURL: "https://shepherd/art.png"))
    }

    @Test func noSeriesOrNoGraphicFallsBackToHopeChurch() {
        #expect(PlanSeriesTheme.decide(series: nil, artURL: nil, current: nil, seriesThemes: themes, hopeID: "hope") == .use("hope"))
        #expect(PlanSeriesTheme.decide(series: "Fall Retreat", artURL: "", current: "", seriesThemes: themes, hopeID: "hope") == .use("hope"))
        #expect(PlanSeriesTheme.decide(series: "Fall Retreat", artURL: nil, current: "hope", seriesThemes: themes, hopeID: "hope") == .keep)
        #expect(PlanSeriesTheme.decide(series: nil, artURL: nil, current: nil, seriesThemes: themes, hopeID: nil) == .keep)
    }

    /// A series picked by hand stays.
    @Test func aHandPickedSeriesIsNeverChanged() {
        #expect(PlanSeriesTheme.decide(series: "God's Promise", artURL: "https://x", current: "custom", seriesThemes: themes, hopeID: "hope") == .keep)
        #expect(PlanSeriesTheme.decide(series: nil, artURL: nil, current: "custom", seriesThemes: themes, hopeID: "hope") == .keep)
    }
}
