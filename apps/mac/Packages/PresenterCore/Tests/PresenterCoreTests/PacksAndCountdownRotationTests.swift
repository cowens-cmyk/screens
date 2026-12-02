import Foundation
import Testing
@testable import PresenterCore

struct PacksInCountdownsTests {
    @Test func countdownsHoldPacks() {
        #expect(BackgroundPacks.pack(ofFolder: "Countdowns/🎄 Christmas") == "🎄 Christmas")
        #expect(BackgroundPacks.pack(ofFolder: "Countdowns") == nil)
        #expect(BackgroundPacks.pack(ofFolder: "Videos/Christmas") == nil)
        #expect(BackgroundPacks.folder(forPack: "Christmas", in: .countdowns) == "Countdowns/Christmas")
        #expect(BackgroundPacks.folder(forPack: nil, in: .countdowns) == "Countdowns")
        #expect(BackgroundPacks.renamed(folder: "Countdowns/Xmas/2024", to: "Christmas") == "Countdowns/Christmas/2024")
    }

    @Test func aPackDroppedOnAnotherGoesInsideIt() {
        #expect(BackgroundPacks.nested(folder: "Worship Backgrounds/GoldNebula_H265_4K", into: "🎄 Christmas", in: .worshipBackgrounds)
            == "Worship Backgrounds/🎄 Christmas/GoldNebula_H265_4K")
        #expect(BackgroundPacks.nested(folder: "Worship Backgrounds/Gold/Slow", into: "Christmas", in: .worshipBackgrounds)
            == "Worship Backgrounds/Christmas/Gold/Slow")
        #expect(BackgroundPacks.nested(folder: "Worship Backgrounds/Christmas", into: "christmas", in: .worshipBackgrounds) == nil)
        #expect(BackgroundPacks.nested(folder: "Worship Backgrounds", into: "Christmas", in: .worshipBackgrounds) == nil)
    }

    @Test func dragPayloadCarriesThePackFolder() {
        let payload = BackgroundPacks.dragPayload(forPackFolder: "Worship Backgrounds/Gold")
        #expect(BackgroundPacks.packFolder(fromDrag: payload) == "Worship Backgrounds/Gold")
        #expect(BackgroundPacks.packFolder(fromDrag: "AF365C7F-D2D2") == nil)
        #expect(BackgroundPacks.packFolder(fromDrag: "mxpack:Videos/Gold") == nil)
        #expect(BackgroundPacks.packFolder(ofFolder: "Worship Backgrounds/Gold/Slow") == "Worship Backgrounds/Gold")
    }

    @Test func aLeadingEmojiStandsInForTheFolder() {
        #expect(BackgroundPacks.leadingEmoji(of: "🎄 Christmas") == "🎄")
        #expect(BackgroundPacks.displayName(of: "🎄 Christmas") == "Christmas")
        #expect(BackgroundPacks.leadingEmoji(of: "Christmas") == nil)
        #expect(BackgroundPacks.leadingEmoji(of: "4K Loops") == nil)
        #expect(BackgroundPacks.displayName(of: "SS Clouds 4k") == "SS Clouds 4k")
    }

    @Test func coversFollowTheirPack() {
        var covers = PackCovers.setting("m1", forPackFolder: "Worship Backgrounds/Christmas", in: nil)
        #expect(PackCovers.cover(forPackFolder: "worship backgrounds/christmas", in: covers) == "m1")
        covers = PackCovers.moving(packFolder: "Worship Backgrounds/Christmas", to: "Worship Backgrounds/🎄 Christmas", in: covers)
        #expect(PackCovers.cover(forPackFolder: "Worship Backgrounds/🎄 Christmas", in: covers) == "m1")
        #expect(PackCovers.cover(forPackFolder: "Worship Backgrounds/Christmas", in: covers) == nil)
        covers = PackCovers.setting(nil, forPackFolder: "Worship Backgrounds/🎄 Christmas", in: covers)
        #expect(covers.isEmpty)
    }
}

struct CountdownRotationTests {
    let videos: [CountdownRotation.Video] = [
        .init(id: "a", folder: "Countdowns"),
        .init(id: "b", folder: "Countdowns"),
        .init(id: "c", folder: "Countdowns"),
        .init(id: "x1", folder: "Countdowns/🎄 Christmas"),
        .init(id: "x2", folder: "Countdowns/🎄 Christmas"),
        .init(id: "v", folder: "Videos"),
    ]

    @Test func christmasCountdownsFromDecemberFirstTo24th() {
        #expect(CountdownRotation.isChristmasSeason("2026-12-01"))
        #expect(CountdownRotation.isChristmasSeason("2026-12-24"))
        #expect(!CountdownRotation.isChristmasSeason("2026-12-25"))
        #expect(!CountdownRotation.isChristmasSeason("2026-11-30"))
        #expect(Set(CountdownRotation.pool(videos, day: "2026-12-06").map(\.id)) == ["x1", "x2"])
        #expect(Set(CountdownRotation.pool(videos, day: "2026-12-27").map(\.id)) == ["a", "b", "c"])
        #expect(Set(CountdownRotation.pool(videos, day: "2027-03-07").map(\.id)) == ["a", "b", "c"])
    }

    @Test func mothersDayCountdownsOnlyOnMothersDay() {
        let all = videos + [.init(id: "m", folder: "Countdowns/💐 Mother's Day")]
        #expect(CountdownRotation.isMothersDay("2027-05-09"))
        #expect(!CountdownRotation.isMothersDay("2027-05-16"))
        #expect(!CountdownRotation.isMothersDay("2027-05-08"))
        #expect(CountdownRotation.pool(all, day: "2027-05-09").map(\.id) == ["m"])
        #expect(!CountdownRotation.pool(all, day: "2027-05-16").map(\.id).contains("m"))
        #expect(!CountdownRotation.pool(all, day: "2027-01-10").map(\.id).contains("m"))
        #expect(!CountdownRotation.pool(all, day: "2026-12-06").map(\.id).contains("m"))
    }

    @Test func silentCountdownsArePassedOver() {
        let videos: [CountdownRotation.Video] = [
            .init(id: "loud", folder: "Countdowns"), .init(id: "mute", folder: "Countdowns", silent: true),
        ]
        for n in 0 ..< 20 {
            #expect(CountdownRotation.pick(planID: "p\(n)", day: "2027-01-10", videos: videos) == "loud")
        }
        // Only silent ones: still one is picked (and warned about).
        #expect(CountdownRotation.pick(planID: "p", day: "2027-01-10", videos: [videos[1]]) == "mute")
    }

    @Test func withNoChristmasPackDecemberUsesTheRest() {
        let plain = videos.filter { !$0.id.hasPrefix("x") }
        #expect(Set(CountdownRotation.pool(plain, day: "2026-12-06").map(\.id)) == ["a", "b", "c"])
        #expect(CountdownRotation.pick(planID: "p", day: "2026-12-06", videos: []) == nil)
    }

    @Test func thePickIsTheSameEveryTimeAndAvoidsRecentOnes() {
        let first = CountdownRotation.pick(planID: "plan-1", day: "2027-01-10", videos: videos)
        #expect(first == CountdownRotation.pick(planID: "plan-1", day: "2027-01-10", videos: videos))
        #expect(["a", "b", "c"].contains(first ?? ""))
        let avoiding = CountdownRotation.pick(planID: "plan-1", day: "2027-01-10", videos: videos, recent: [first!])
        #expect(avoiding != first)
        // Every one used lately: still picks one.
        #expect(CountdownRotation.pick(planID: "plan-1", day: "2027-01-10", videos: videos, recent: ["a", "b", "c"]) != nil)
        // Different plans spread across the videos.
        let picks = Set((0 ..< 30).compactMap { CountdownRotation.pick(planID: "plan-\($0)", day: "2027-01-10", videos: videos) })
        #expect(picks.count == 3)
    }

    @Test func onlyUpcomingPlansWithAnEmptyCountdownGetOne() {
        var countdown = ServiceItem(id: "cd", itemKind: .media, name: "Countdown", refId: "")
        countdown.isCountdown = true
        var plan = Service(id: "p", name: "Sunday", serviceDate: "2026-12-06", items: [countdown])
        #expect(CountdownRotation.needsVideo(plan, today: "2026-12-01") == "cd")
        #expect(CountdownRotation.needsVideo(plan, today: "2026-12-06") == "cd")
        #expect(CountdownRotation.needsVideo(plan, today: "2026-12-07") == nil)
        #expect(CountdownRotation.needsVideo(plan, today: "2026-11-28") == nil, "more than a week out: not yet")
        plan.items[0].refId = "chosen"
        #expect(CountdownRotation.needsVideo(plan, today: "2026-12-01") == nil)
        plan.items[0].refId = ""
        plan.isTemplate = true
        #expect(CountdownRotation.needsVideo(plan, today: "2026-12-01") == nil)
    }

    @Test func recentMeansThePlansWithinFourWeeks() {
        func plan(_ id: String, _ day: String, _ video: String) -> Service {
            var countdown = ServiceItem(id: "cd-" + id, itemKind: .media, name: "Countdown", refId: video)
            countdown.isCountdown = true
            return Service(id: id, name: id, serviceDate: day, items: [countdown])
        }
        let me = plan("me", "2026-12-06", "")
        let plans = [me, plan("a", "2026-11-29", "v1"), plan("b", "2026-12-27", "v2"), plan("c", "2027-01-31", "v3"), plan("d", "2026-12-13", "")]
        #expect(CountdownRotation.recentVideos(around: me, in: plans) == ["v1", "v2"])
    }
}

/// A media tile's trash button has the top right corner to itself: the loop
/// badge used to sit under it there, and the button was hard to hit.
@Test func theTrashButtonAndLoopBadgeDontOverlap() throws {
    let bin = try #require(SourceSweep.app().file("MediaLibraryView.swift")).text
    #expect(bin.contains(".overlay(alignment: .bottomLeading) {\n                if item?.playsLooping == true {"))
    #expect(!bin.contains(".overlay(alignment: .topTrailing) {\n                if item?.playsLooping == true {"))
}

/// Choose Thumbnail… uses the id the import hands back: looking the new
/// picture up in the library right after the import missed it.
@Test func aChosenThumbnailIsTheImportedPicture() throws {
    let model = try #require(SourceSweep.app().file("BackgroundPacksModel.swift")).text
    #expect(model.contains("if let added = await importFiles([url], placement: placement).first {"))
}

/// The top bar's Levels meter measures only media: turning it on must never
/// open an audio input (a microphone), and a silent meter must not redraw.
@Test func theLevelsMeterLeavesTheInputsAlone() throws {
    let sweep = try SourceSweep.app()
    let mixer = try #require(sweep.file("AudioMixerController.swift")).text
    let start = try #require(mixer.range(of: "func setMediaMetering(_ enabled: Bool) {"))
    let end = try #require(mixer.range(of: "func resetMediaPeakHold()", range: start.upperBound..<mixer.endIndex))
    let body = String(mixer[start.lowerBound..<end.lowerBound])
    #expect(!body.contains("attachInputMeters"))
    #expect(!body.contains("audioInputs"))
    #expect(body.contains("if nextVideo != mediaVideoMeter { mediaVideoMeter = nextVideo }"))
    #expect(mixer.contains("let metering = meteringRefCount > 0 || mediaMeteringRefCount > 0"))
    let bar = try #require(sweep.file("TopBar.swift")).text
    #expect(bar.contains("TopBarLevelsCell(mixer: controls.mixer)"))
}

/// The stage's Clock layout: the time, big, with its label.
@Test func theClockLayoutIsTheTime() {
    let layout = ConfidenceLayoutTemplate.clock.make(name: "Stage — Clock")
    #expect(layout.objects.count == 2)
    #expect(layout.objects.contains { $0.textLink?.source == TextSourceKind.clock })
}

/// A double-click in the media bin takes over every screen: everything
/// visual comes down, the media goes up in front, a video that plays once
/// fades to black at its end and leaves the stage on the clock.
@Test func aDoubleClickTakesOverTheScreens() throws {
    let sweep = try SourceSweep.app()
    let bin = try #require(sweep.file("MediaLibraryView.swift")).text
    #expect(bin.contains(".simultaneousGesture(TapGesture(count: 2).onEnded { takeOver(entry) })"))
    let controls = try #require(sweep.file("ServiceControls.swift")).text
    #expect(controls.contains("let visual: [LayerKind] = [.slide, .loopingVideos, .stillGraphics, .videos, .videoInput]"))
    #expect(controls.contains("item.classification = .foreground"))
    #expect(controls.contains("if playsOnce { item.endAction = .fadeToBlack }"))
    #expect(controls.contains("ShowSetup.shared.stageLayoutOverride = StageLayouts.clockID"))
    let stage = try #require(sweep.file("StageDisplay.swift")).text
    #expect(stage.contains("case clockID: clockFallback"))
}

/// Clear All from the big button, the bar, the popover and F1 fades the
/// screens to black, fades the sound, and leaves the livestream clear; the
/// big button sits over Black in the Screens column and beside the folded
/// strip.
@Test func clearAllFadesEverythingAndIsAlwaysAtHand() throws {
    let sweep = try SourceSweep.app()
    let controls = try #require(sweep.file("ServiceControls.swift")).text
    #expect(controls.contains("func clearEverything()"))
    #expect(controls.contains("audio.stop(fade: Self.clearEverythingSeconds)"))
    #expect(controls.contains("ShowSetup.shared.streamMode = .off"))
    let panel = try #require(sweep.file("MonitorsPanel.swift")).text
    #expect(panel.contains("ClearAllBar(controls: controls)\n                BlackBar(controls: controls)"))
    let shell = try #require(sweep.file("PlanShell.swift")).text
    #expect(shell.contains("ClearAllBar(controls: controls, compact: true)"))
    let keys = try #require(sweep.file("KeyboardShortcuts.swift")).text
    #expect(keys.contains("case .clearAll: controls.clearEverything()"))
}

/// Every imported video is measured and the audio check asks about one far
/// from −16 LUFS or a countdown with no sound; leveling is a gain applied in
/// the video's audio tap, never a change to the file.
@Test func importsAreMeasuredAndLevelingIsAGain() throws {
    let sweep = try SourceSweep.app()
    let model = try #require(sweep.file("AppModel.swift")).text
    #expect(model.contains("if !ids.isEmpty { Task { await self.checkAudioLevels(ids, ask: true) } }"))
    let check = try #require(sweep.file("AudioLevelCheck.swift")).text
    #expect(check.contains("media.levelGainDB = gain"))
    #expect(check.contains("Task.detached(priority: .background)"))
    let controls = try #require(sweep.file("ServiceControls.swift")).text
    #expect(controls.contains("gainDB: item.levelGainDB"))
}
