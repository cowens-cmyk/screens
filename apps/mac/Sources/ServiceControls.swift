import AVFoundation
import CameraKit
import Foundation
import MediaEngine
import NDIKit
import Observation
import PresenterCore
import QuartzCore
import RenderEngine
import SlideScene

@MainActor
@Observable
final class ServiceControls {
    private(set) var state = ShowState()

    let appModel: AppModel

    let render: RenderContext
    private let blobs: BlobStore?

    let audio: AudioController

    let timers: TimersController

    let media: MediaTransportController

    /// Plays a capture device's sound while its video input is on air. The
    /// Mixer panel is gone; this keeps that audio path.
    let mixer: AudioMixerController

    private var liveMediaIDs: Set<String> = [] {
        didSet { liveMediaBox.value = liveMediaIDs }
    }

    /// liveMediaIDs, readable off the main thread by a video starting up.
    @ObservationIgnored private let liveMediaBox = Locked<Set<String>>([])

    private var transitionResweepScheduled = false

    /// The screens' controls, for the media bin's double-click (it is shown
    /// in several places that don't all hold them). One per app.
    @ObservationIgnored static weak var current: ServiceControls?

    init(appModel: AppModel, render: RenderContext) {
        defer { Self.current = self }
        self.appModel = appModel
        self.render = render
        self.blobs = try? BlobStore(libraryRoot: appModel.client.rootURL)
        self.audio = AudioController(appModel: appModel, media: render.media)
        self.timers = TimersController(render: render)
        self.timers.moveUndo = appModel.moveUndo
        self.media = MediaTransportController(appModel: appModel, render: render)
        self.mixer = AudioMixerController(audio: audio)

        appModel.decks.onFillLanded = { [weak self] id in
            self?.presentationFillDidLand(id)
        }

        watchLiveOrder()

        ShowScreens.ensure(render: render)
        ShowSetup.shared.onSideTVsChange = { [weak self] in self?.apply() }
        NDIScreenOutputs.shared.restore(render: render)
        DeckLinkScreenOutputs.shared.restore(render: render)
        DeckLinkAutoSetup.shared.start()

        VideoInputInventory.shared.warmUp(render: render)

        AudioInputInventory.shared.warmUp()

        mixer.syncPlaythroughs()

        audio.onTransportChanged = { [weak self] in self?.pushAudioVisibility() }
        VideoInputInventory.shared.onConnectedChanged = { [weak self] connected in
            self?.pushConnectedInputVisibility(connected)
        }
        render.media.setPlaybackProblemHandler { [weak self] id, problem in
            Task { @MainActor in self?.videoReported(problem, mediaID: id) }
        }
        ensureSermonTimer()
    }

    private func pushAudioVisibility() {
        let now = Date()
        var wanted: VideoCountdown?
        if let transport = audio.nowPlayingTransport {
            wanted = VideoCountdown(
                name: transport.name, duration: transport.duration,
                position: transport.elapsed, anchoredAt: now,
                isPlaying: transport.isPlaying
            )
        }
        let current = render.confidenceInfo.audioCountdown
        if let wanted, let current,
           wanted.name == current.name,
           wanted.duration == current.duration,
           wanted.isPlaying == current.isPlaying,
           abs(current.remaining(at: now) - wanted.remaining(at: now)) < 0.3 {
            return 
        }
        if wanted == nil && current == nil { return }
        var info = render.confidenceInfo
        info.audioCountdown = wanted
        render.confidenceInfo = info
    }

    private func pushLiveInputVisibility(_ ids: Set<String>) {
        let sorted = ids.sorted()
        guard render.confidenceInfo.activeLiveInputIds != sorted else { return }
        var info = render.confidenceInfo
        info.activeLiveInputIds = sorted
        render.confidenceInfo = info
    }

    private func pushConnectedInputVisibility(_ connected: [String]) {
        guard render.confidenceInfo.connectedLiveInputIds != connected else { return }
        var info = render.confidenceInfo
        info.connectedLiveInputIds = connected
        render.confidenceInfo = info
    }

    private(set) var liveContextID: String?
    private(set) var liveOccurrence: Int?

    /// The order the live deck plays in now: the one it went up with, until
    /// its plan item is given another.
    @ObservationIgnored private var liveArrangementID: String?
    /// The slides `liveOccurrence` counts along, by id.
    @ObservationIgnored private var liveOrder: [String] = []

    /// The deck on the screens as it is now, with the order it plays in, for
    /// whatever moves along it. `state.liveSlide` keeps both as they were
    /// when the slide went up.
    var liveDeck: (presentation: Presentation, arrangementId: String?)? {
        guard let held = state.liveSlide?.presentation else { return nil }
        return (appModel.presentation(held.id) ?? held, liveArrangementID)
    }

    /// A deck's order was changed on a grid with no plan behind it.
    func liveOrderChosen(_ arrangementID: String?, contextID: String) {
        guard liveContextID == contextID else { return }
        liveArrangementID = arrangementID
        followLiveOrder()
    }

    /// Keeps the live place on its slide when the order around it changes
    /// (a section taken out, moved or sung again, a slide added, an undo,
    /// another Mac's edit), wherever the change was made. Without it the
    /// next press skipped slides or went back over some.
    private func followLiveOrder(in fresh: Presentation? = nil) {
        guard let contextID = liveContextID, let occurrence = liveOccurrence,
              let live = state.liveSlide, let id = live.presentation?.id,
              let deck = fresh ?? appModel.heldPresentation(id) else { return }
        if let serviceID = appModel.currentServiceID,
           let item = (try? appModel.service(serviceID))?.items.first(where: { $0.id == contextID }),
           item.refId == id {
            liveArrangementID = item.arrangementId
        }
        let order = SlideSceneBuilder.arrangedSlides(for: deck, arrangementId: liveArrangementID).map(\.id)
        guard order != liveOrder else { return }
        let followed = LiveOccurrence.follow(slideID: live.slide.id, from: occurrence, in: liveOrder, to: order)
        liveOrder = order
        if let followed { setLivePlace(contextID, followed) }
        refreshNextSlide()
    }

    private func watchLiveOrder() {
        withObservationTracking { [appModel] in
            _ = appModel.version(of: .presentation)
            _ = appModel.version(of: .service)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.watchLiveOrder()
                self?.followLiveOrder()
            }
        }
    }

    /// Moves the live place, writing each half only when it changes: a
    /// write of the same value still re-runs every view that reads it, and
    /// the plan's sidebar and pages read these on every fire.
    private func setLivePlace(_ contextID: String?, _ occurrence: Int?) {
        if liveContextID != contextID { liveContextID = contextID }
        if liveOccurrence != occurrence { liveOccurrence = occurrence }
        syncTileMarks()
    }

    /// One slide tile on a grid: the item (or deck) it fires in, and its
    /// place there.
    struct TileKey: Hashable {
        let contextID: String
        let occurrence: Int
    }

    /// What a tile shows about the show: live (with its build step), or
    /// next for the arrow key.
    struct TileMark: Equatable {
        var isLive = false
        var step: Int?
        var isNext = false
        /// Clicked, and waiting for its camera to reach its preset.
        var isMovingCamera = false
    }

    /// Each tile reads its own mark here rather than liveContextID,
    /// liveOccurrence, nextPlace and the build step, which every tile on
    /// the page shared: a fire re-ran all of them. Now it re-runs the tile
    /// that stopped being live or next and the one that became so.
    @ObservationIgnored private let tileMarks = KeyedValues<TileKey, TileMark>(absent: TileMark())

    func tileMark(contextID: String?, occurrence: Int) -> TileMark {
        guard let contextID else { return TileMark() }
        return tileMarks.value(TileKey(contextID: contextID, occurrence: occurrence))
    }

    /// Whether the slide on the screens is one of these places in an item
    /// (a section of its order). Read from the tiles' own marks, so a fire
    /// re-runs the section it leaves and the one it enters, not every one.
    func isLive(contextID: String?, places: Range<Int>) -> Bool {
        guard contextID != nil else { return false }
        return places.contains { tileMark(contextID: contextID, occurrence: $0).isLive }
    }

    private func syncTileMarks() {
        var marks: [TileKey: TileMark] = [:]
        if let contextID = liveContextID, let occurrence = liveOccurrence {
            marks[TileKey(contextID: contextID, occurrence: occurrence)] = TileMark(
                isLive: true, step: state.slideAnimationStep?.consumed)
        }
        if let next = nextPlace {
            marks[TileKey(contextID: next.contextID, occurrence: next.occurrence), default: TileMark()].isNext = true
        }
        if let wait = cameraWait, let contextID = wait.contextID, let occurrence = wait.occurrence {
            marks[TileKey(contextID: contextID, occurrence: occurrence), default: TileMark()].isMovingCamera = true
        }
        tileMarks.set(marks)
    }

    private(set) var keyboardFires = 0

    func noteKeyboardFire() {
        keyboardFires += 1
        LiveAssist.shared.operatorTookOver()
        InputTrailRecorder.shared.noteKeyboardFire()
    }

    weak var actionRouter: ActionRouter?

    weak var serviceTracking: ServiceTimingController?

    private(set) var mediaFireContexts: [String: String] = [:]

    /// The plan item whose video ended and took itself down (its end action
    /// is Stop or Fade to Black). Next carries on from it instead of going
    /// back to the top of the plan. Anything else going up forgets it.
    private var endedPlanMediaItemID: String?

    /// Where Next and Previous start in the plan, given its items' ids in
    /// run order (PlanSlideSteps.step). With no plan slide up, a plan video
    /// on the screens (the countdown, an announcement) is where the plan
    /// is, so the next press goes to the item after it, not the walk-in.
    func planStepStart(order: [String]) -> PlanSlideSteps.Start {
        if let itemID = liveContextID, let occurrence = liveOccurrence {
            return .slide(PlanSlideSteps.Place(itemID: itemID, occurrence: occurrence))
        }
        let liveMediaItems = Set(mediaFireContexts.filter { isMediaLive($0.key) }.values)
        if let itemID = order.last(where: liveMediaItems.contains) { return .item(itemID) }
        if let ended = endedPlanMediaItemID, order.contains(ended) { return .item(ended) }
        return state.liveSlide == nil ? .clear : .elsewhere
    }

    /// `autoAdvanced` marks a fire made by a slide's own timing rather than
    /// by anyone: see land(). `cameraReady` marks a camera slide whose camera
    /// has been sent to its preset already.
    func fire(
        slide incoming: Slide, in presentation: Presentation, arrangementId: String? = nil,
        contextID: String? = nil, occurrence: Int? = nil, autoAdvanced: Bool = false,
        cameraReady: Bool = false
    ) {
        // Somebody clicked a camera slide and its camera is on the way: a
        // slideshow's own timing doesn't take its place.
        if autoAdvanced, !cameraReady, cameraWait != nil { return }
        // The Transition plays its video once, in front, on every screen,
        // and walks on into the message at its end, however its video was
        // dropped on (TransitionPlayback).
        let slide = isTransition(presentationID: presentation.id, contextID: contextID)
            ? transitionSlide(incoming, in: presentation) : incoming

        let place = CameraWait(
            slideID: slide.id, presentationID: presentation.id, contextID: contextID, occurrence: occurrence)
        // Clicked again while its camera moves: show it now, as it is.
        let showsNow = cameraReady || cameraWait == place
        settlePending()
        if !showsNow, moveCameras(for: slide, at: place, then: { [weak self] in
            self?.fire(
                slide: slide, in: presentation, arrangementId: arrangementId, contextID: contextID,
                occurrence: occurrence, autoAdvanced: autoAdvanced, cameraReady: true)
        }) { return }
        let handoff = state.handoff(to: slide, incomingOverrides: [])
        if handoff.wait > 0 {
            state.dismissLooks(handoff.leaving, atHostTime: CACurrentMediaTime())
            apply()
            let settled = nextFireArrivesSettled
            pendingHandoff = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(handoff.wait))
                guard let self, !Task.isCancelled else { return }
                self.pendingHandoff = nil
                self.nextFireArrivesSettled = settled
                defer { self.nextFireArrivesSettled = false }
                self.fire(
                    slide: slide, in: presentation, arrangementId: arrangementId, contextID: contextID,
                    occurrence: occurrence, autoAdvanced: autoAdvanced, cameraReady: true)
            }
            return
        }

        let themeID = presentation.themeId(for: slide)
        switch appModel.resident.themes.fireRead(themeID) {
        case .now(let theme):
            land(
                slide: slide, in: presentation, theme: theme, arrangementId: arrangementId,
                contextID: contextID, occurrence: occurrence, autoAdvanced: autoAdvanced)
        case .afterFill:
            let settled = nextFireArrivesSettled
            pendingHandoff = Task { @MainActor [weak self] in
                await self?.appModel.themesFilled([themeID])
                if let self, !Task.isCancelled {
                    self.pendingHandoff = nil
                    self.nextFireArrivesSettled = settled
                    self.land(
                        slide: slide, in: presentation, theme: self.appModel.theme(themeID),
                        arrangementId: arrangementId, contextID: contextID, occurrence: occurrence,
                        autoAdvanced: autoAdvanced)
                    self.nextFireArrivesSettled = false
                }
            }
        }
    }

    private func land(
        slide: Slide, in presentation: Presentation, theme: Theme?, arrangementId: String?,
        contextID: String?, occurrence: Int?, autoAdvanced: Bool = false
    ) {
        landings += 1
        let landing = landings
        endedPlanMediaItemID = nil

        let deckWasLive = livePresentationID == presentation.id
        if !deckWasLive {
            applyScreenDefaults(for: presentation, contextID: contextID)
        }
        // The stage's mode is settled before the type's actions run: a mode
        // change clears each screen's layout, and coming out of Before
        // Service after them would wipe a Set Stage Layout they just made.
        followBeforeService(
            slide: slide, in: presentation, arrangementId: arrangementId, contextID: contextID,
            occurrence: occurrence)
        if !deckWasLive {
            actionRouter?.presentationDidGoLive(presentation)
        }
        // A slide that advanced by itself while a video plays once on the
        // screens (a looping slideshow the video went up over) isn't anyone
        // taking over: the video keeps the livestream, and its plan keeps
        // its move to the next item when it ends.
        let underVideo = autoAdvanced && screenVideoID.map(isMediaLive) == true
        // The walk-in slideshow's and the announcements' own videos (a
        // welcome loop, the logo) leave the stage as it is. Only those two:
        // the walkout and the plan's closing video are on Before Service
        // too, and theirs still show as videos. A slideshow slide landing
        // under a video someone put up over it changes nothing, so that
        // video keeps the stage it was given.
        if !underVideo {
            let holds = holdsStageThroughVideos(presentation, contextID: contextID)
            if ShowSetup.shared.stageHoldsThroughVideos != holds { ShowSetup.shared.stageHoldsThroughVideos = holds }
        }

        let own = RenderContext.sceneTransition(from: slide.transition)
        if let own {
            render.nextLiveTransitions[.slide] = own
        }
        let mediaBefore = state.liveMedia
        // The countdown at 0:00, or another video fired on its own that has
        // played out, comes down rather than sit frozen behind this slide's
        // words. It goes with the slide's transition, as below.
        let now = Date()
        state.clearEndedMedia(before: slide, presentation: presentation, arrangementId: arrangementId) { cue in
            guard let transport = render.media.transport(id: cue.mediaId) else { return false }
            return !transport.isLooping && MediaTransportController.isFinished(transport, at: now)
        }
        state.fire(
            slide: slide, presentation: presentation,
            theme: theme, arrangementId: arrangementId,

            atHostTime: CACurrentMediaTime(),

            arrivesSettled: nextFireArrivesSettled
        )
        // The media the slide puts up or takes down (a video slide's clip,
        // a song's background) changes with the slide's transition, not the
        // media one: the slideshow's video slides are nothing but media.
        for (layer, transition) in SlideTransitions.carried(
            own ?? RenderContext.roomDefault(for: .slide), from: mediaBefore, to: state.liveMedia)
        where render.nextLiveTransitions[layer] == nil {
            render.nextLiveTransitions[layer] = transition
        }
        setLivePlace(contextID, occurrence)
        liveArrangementID = arrangementId
        liveOrder = SlideSceneBuilder.arrangedSlides(for: presentation, arrangementId: arrangementId).map(\.id)

        serviceTracking?.noteItemFired(serviceItemID: contextID)
        refreshNextSlide()
        // After the fire, not before: a new livestream design starts its
        // picture from what is live when the stream switches to it, and
        // that must be this slide, not the one it replaces.
        actionRouter?.noteLiveTheme(theme, slide: slide, contextID: contextID, wentLive: !underVideo)
        apply()

        for object in slide.objects.map(SlideObjectNormalization.normalized) {
            if let id = SlideSceneBuilder.fillMediaID(object),
               !resolvedLoops(override: object.fill?.loops, mediaID: id) {
                restart(mediaID: id)
            }
        }

        if let background = SlideSceneBuilder.effectiveBackground(
            slide: slide, presentation: presentation, arrangementId: arrangementId
        ), SlideSceneBuilder.layerKind(background.layer) == .videos,
           !resolvedLoops(override: background.loops, mediaID: background.mediaId),
           let transport = render.media.transport(id: background.mediaId),
           MediaTransportController.isFinished(transport, at: Date()) {
            restart(mediaID: background.mediaId)
        }

        if !deckWasLive {
            appModel.markUsed(presentation.id)
        }

        // The item's lighting cue and macros first, so the slide's own
        // actions and the song-section note land after them.
        // A library deck fires with its own id as the context (the grid, the
        // Local API), which isn't a plan item: the walk-in check still runs.
        // Macros and the slide's own actions can fire another slide, which
        // lands inside this one. Once one has, its lighting cue and its
        // timing stand, and this slide's are left out.
        let wasPlanItem = contextID.map { planItemWentLive($0, ownActions: slide.actions ?? []) } ?? false
        if !wasPlanItem, !deckWasLive {
            preServiceWentLive(presentation)
        }
        guard landings == landing else { return }
        actionRouter?.slideDidFire(slide, contextID: contextID)
        ChurchBrowserWindow.slideWentLive(slide)
        armAutoAdvance(for: slide, in: presentation, keepingMediaAdvance: underVideo)
    }

    /// Counts slides landing, so a land can tell when an action it ran
    /// landed another slide before it finished.
    private var landings = 0

    func advance(steps: Int, settled: Bool = false, otherwise fireSlide: () throws -> Void) rethrows {
        guard steps != 0 else { return }
        if settled, steps > 0 {
            nextFireArrivesSettled = true
            defer { nextFireArrivesSettled = false }
            try fireSlide()
            return
        }
        if steps > 0 {
            if state.advanceStep(atHostTime: CACurrentMediaTime()) {
                apply()
                syncAutoAdvanceArming()
                return
            }
        } else if state.unadvanceStep() {
            apply()
            syncAutoAdvanceArming()
            return
        }
        try fireSlide()
    }

    private var nextFireArrivesSettled = false

    private var pendingHandoff: Task<Void, Never>?

    private func settlePending() {
        pendingHandoff?.cancel()
        pendingHandoff = nil
        if cameraWait != nil {
            cameraWait = nil
            syncTileMarks()
        }
    }

    /// A camera slide that was clicked and waits for its camera.
    private struct CameraWait: Equatable {
        var slideID: String
        var presentationID: String
        var contextID: String?
        var occurrence: Int?
    }
    private var cameraWait: CameraWait?

    /// How long a camera's picture runs behind the camera itself: the last
    /// of the move is still on its way when the camera says it's there.
    private static let cameraPictureLag: Double = 0.2

    /// Sends the slide's cameras to their presets, then runs `land`. What's
    /// on the screens stays up meanwhile, so nobody sees the camera swing
    /// around; a camera that doesn't answer isn't waited for. False when the
    /// slide moves no camera. Firing anything else, or clearing, drops it.
    private func moveCameras(for slide: Slide, at place: CameraWait, then land: @escaping @MainActor () -> Void) -> Bool {
        let moves = CameraSlides.moves(on: slide).compactMap { shot -> (name: String, host: String, preset: Int)? in
            guard let preset = shot.preset, let host = VideoInputInventory.shared.networkHost(id: shot.inputID)
            else { return nil }
            return (VideoInputInventory.shared.entry(id: shot.inputID)?.name ?? host, host, preset)
        }
        guard !moves.isEmpty else { return false }
        cameraWait = place
        syncTileMarks()
        let settled = nextFireArrivesSettled
        pendingHandoff = Task { @MainActor [weak self] in
            await withTaskGroup(of: String.self) { group in
                for move in moves {
                    group.addTask {
                        let outcome = await CameraPreset.go(to: move.preset, host: move.host)
                        return "\(move.name) to preset \(move.preset): \(outcome)"
                    }
                }
                for await line in group { DiagnosticsStore.shared.note("camera.preset", detail: line) }
            }
            try? await Task.sleep(for: .seconds(Self.cameraPictureLag))
            guard let self, !Task.isCancelled else { return }
            self.pendingHandoff = nil
            self.nextFireArrivesSettled = settled
            defer { self.nextFireArrivesSettled = false }
            land()
        }
        return true
    }

    var slideAnimationStep: (consumed: Int, total: Int)? { state.slideAnimationStep }

    private var exitSweep: Timer?

    private func syncExitSweep() {
        let needsSweep = state.hasPendingExits
        if needsSweep, exitSweep == nil {
            let clock = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.state.sweepFinishedExits(now: CACurrentMediaTime()) {
                        self.exitLanded()
                    }
                    if !self.state.hasPendingExits {
                        self.exitSweep?.invalidate()
                        self.exitSweep = nil
                    }
                }
            }
            RunLoop.main.add(clock, forMode: .common)
            exitSweep = clock
        } else if !needsSweep, let clock = exitSweep {
            clock.invalidate()
            exitSweep = nil
        }
    }

    private func exitLanded() {
        if state.liveSlide == nil, liveContextID != nil {
            setLivePlace(nil, nil)
            cancelAutoAdvance()
            refreshNextSlide()
        }
        apply()
        syncFlashClock()
    }

    private var autoAdvanceTimer: Timer?

    private var autoAdvancePoll: Timer?
    private var autoAdvanceWatch: (slideID: String, mediaID: String, armedAt: Date)?

    private static let autoAdvanceWatchGraceSeconds: Double = 10

    struct AutoAdvancePending: Equatable {

        var firesAt: Date?

        var mediaID: String?

        var delaySeconds: Double = 0
    }
    private(set) var autoAdvancePending: AutoAdvancePending?

    private(set) var autoAdvancePaused = false
    private var autoAdvanceHeldRemaining: TimeInterval?

    private enum AdvanceTimedContext {
        case slide(String)
        case mediaItem(serviceItemID: String, mediaID: String)
    }
    private var advanceTimedContext: AdvanceTimedContext?

    func autoAdvanceRemaining(at date: Date = Date()) -> TimeInterval? {
        guard let pending = autoAdvancePending else { return nil }
        if autoAdvancePaused, let held = autoAdvanceHeldRemaining { return held }
        if let firesAt = pending.firesAt { return max(firesAt.timeIntervalSince(date), 0) }
        if let mediaID = pending.mediaID,
           let transport = render.media.transport(id: mediaID), transport.duration > 0 {
            let remaining = (transport.duration - transport.position(at: date))
                / max(transport.rate, 0.01)
            return max(remaining + pending.delaySeconds, 0)
        }
        return nil
    }

    /// The whole wait the slide (or plan video) was given before it moves
    /// on, so the Screens panel can show how far through it is. Kept through
    /// a hold; a wait that follows a video is the video's length plus its
    /// delay instead.
    private var autoAdvanceTotalSeconds: Double?

    /// How far through its wait what's on screen is, 0 to 1; nil when
    /// nothing is waiting to move on by itself.
    func autoAdvanceProgress(at date: Date = Date()) -> Double? {
        guard let pending = autoAdvancePending, let remaining = autoAdvanceRemaining(at: date) else { return nil }
        var total = autoAdvanceTotalSeconds
        if pending.firesAt == nil, let mediaID = pending.mediaID,
           let transport = render.media.transport(id: mediaID), transport.duration > 0 {
            total = transport.duration / max(transport.rate, 0.01) + pending.delaySeconds
        }
        guard let total, total > 0 else { return nil }
        return min(max(1 - remaining / total, 0), 1)
    }

    func setAutoAdvancePaused(_ paused: Bool) {
        guard paused != autoAdvancePaused, autoAdvancePending != nil else { return }
        autoAdvancePaused = paused
        if paused {
            if let timer = autoAdvanceTimer ?? mediaAdvanceTimer {
                autoAdvanceHeldRemaining = max(timer.fireDate.timeIntervalSinceNow, 0)
            }
            autoAdvanceTimer?.invalidate()
            autoAdvanceTimer = nil
            mediaAdvanceTimer?.invalidate()
            mediaAdvanceTimer = nil

        } else if let held = autoAdvanceHeldRemaining {
            autoAdvanceHeldRemaining = nil
            switch advanceTimedContext {
            case .slide(let slideID):
                scheduleAutoAdvanceDelay(held, from: slideID)
            case .mediaItem(let serviceItemID, let mediaID):
                scheduleMediaAdvanceDelay(held, from: serviceItemID, mediaID: mediaID)
            case nil:
                break
            }
        }
    }

    private func clearAdvanceVisibility() {
        autoAdvancePending = nil
        autoAdvancePaused = false
        autoAdvanceHeldRemaining = nil
        advanceTimedContext = nil
        autoAdvanceTotalSeconds = nil
    }

    private func cancelAutoAdvance() {
        autoAdvanceTimer?.invalidate()
        autoAdvanceTimer = nil
        autoAdvancePoll?.invalidate()
        autoAdvancePoll = nil
        autoAdvanceWatch = nil
        autoAdvanceArmTimer?.invalidate()
        autoAdvanceArmTimer = nil
        autoAdvanceAwaitingSteps = nil
        clearAdvanceVisibility()
    }

    private var autoAdvanceAwaitingSteps: String?

    private var autoAdvanceArmTimer: Timer?

    private func syncAutoAdvanceArming() {
        guard let waitingID = autoAdvanceAwaitingSteps ?? advanceTimedContextSlideID,
              let live = state.liveSlide, live.slide.id == waitingID,
              state.slideAdvanceCount > 0,
              effectiveAdvance(
                  slide: live.slide, presentation: live.presentation
              ) != nil
        else { return }
        autoAdvanceArmTimer?.invalidate()
        autoAdvanceArmTimer = nil
        guard let completedAt = state.slideStepsCompletedAt() else {

            autoAdvanceTimer?.invalidate()
            autoAdvanceTimer = nil
            autoAdvancePoll?.invalidate()
            autoAdvancePoll = nil
            autoAdvanceWatch = nil
            clearAdvanceVisibility()
            autoAdvanceAwaitingSteps = live.slide.id
            return
        }
        autoAdvanceAwaitingSteps = nil
        let remaining = completedAt - CACurrentMediaTime()
        if remaining <= 0 {
            armAutoAdvanceTimers(for: live.slide, in: live.presentation)
            return
        }
        let slideID = live.slide.id
        let timer = Timer(timeInterval: remaining, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let live = self.state.liveSlide,
                      live.slide.id == slideID,
                      self.state.slideStepsCompletedAt() != nil else { return }
                self.autoAdvanceArmTimer = nil
                self.armAutoAdvanceTimers(for: live.slide, in: live.presentation)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        autoAdvanceArmTimer = timer
    }

    private var advanceTimedContextSlideID: String? {
        if case .slide(let id) = advanceTimedContext { return id }
        return nil
    }

    private func armAutoAdvance(
        for slide: Slide, in presentation: Presentation?, keepingMediaAdvance: Bool = false
    ) {
        cancelAutoAdvance()

        if !keepingMediaAdvance { cancelMediaAdvance() }
        armVideoEndClear(for: slide, in: presentation)

        guard effectiveAdvance(
            slide: slide, presentation: presentation
        ) != nil else { return }

        if state.slideAdvanceCount > 0 {
            autoAdvanceAwaitingSteps = slide.id
            return
        }
        armAutoAdvanceTimers(for: slide, in: presentation)
    }

    private func armAutoAdvanceTimers(for slide: Slide, in presentation: Presentation?) {
        guard let advance = effectiveAdvance(
            slide: slide, presentation: presentation
        ) else { return }
        if advance.afterPlayback ?? false, let mediaID = autoAdvanceMediaID(for: slide) {
            autoAdvanceWatch = (slide.id, mediaID, Date())
            autoAdvancePending = AutoAdvancePending(
                mediaID: mediaID, delaySeconds: advance.delaySeconds
            )

            let poll = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.autoAdvancePollTick() }
            }
            RunLoop.main.add(poll, forMode: .common)
            autoAdvancePoll = poll
            return
        }

        scheduleAutoAdvanceDelay(advance.delaySeconds, from: slide.id)
    }

    private func scheduleAutoAdvanceDelay(_ seconds: Double, from slideID: String) {

        let delay = max(seconds, 0.1)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.fireAutoAdvance(from: slideID)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        autoAdvanceTimer = timer
        autoAdvancePending = AutoAdvancePending(firesAt: Date().addingTimeInterval(delay))
        // Coming back from a hold, the wait is still the one it started with.
        if autoAdvanceTotalSeconds == nil { autoAdvanceTotalSeconds = delay }
        advanceTimedContext = .slide(slideID)
    }

    /// The slide's timing (its own, else its presentation's), else what its
    /// video does at its end (SlideVideoEnd): a video that plays once in
    /// front goes on to the next slide unless it's set otherwise.
    private func effectiveAdvance(slide: Slide, presentation: Presentation?) -> AutoAdvance? {
        if case .advance(let advance) = videoEndOutcome(slide: slide, presentation: presentation) { return advance }
        return nil
    }

    func videoEndOutcome(slide: Slide, presentation: Presentation?) -> SlideVideoEnd.Outcome {
        let found = slideVideo(slide)
        return SlideVideoEnd.outcome(
            slideAdvance: slide.autoAdvance, presentationAdvance: presentation?.autoAdvance,
            slideEnd: slide.videoEnd, video: found?.item, inFront: found?.inFront ?? false,
            cueLoops: found?.loops)
    }

    /// The slide's video: its background, or a video filling an object;
    /// whether it plays in front, and whether the slide makes it loop.
    func slideVideo(_ slide: Slide) -> (item: MediaItem, inFront: Bool, loops: Bool?)? {
        if let background = slide.background, !background.mediaId.isEmpty,
           let item = appModel.media(background.mediaId), item.mediaKind == .video {
            return (item, isForegroundVideo(background), background.loops)
        }
        for object in slide.objects {
            guard let id = SlideSceneBuilder.fillMediaID(object),
                  let item = appModel.media(id), item.mediaKind == .video
            else { continue }
            return (item, true, nil)
        }
        return nil
    }

    /// A slide whose video is set to Fade to Black or Clear: its video comes
    /// down when it ends.
    private var videoEndClearPoll: Timer?

    private func armVideoEndClear(for slide: Slide, in presentation: Presentation?) {
        videoEndClearPoll?.invalidate()
        videoEndClearPoll = nil
        guard case .clear(let fade) = videoEndOutcome(slide: slide, presentation: presentation),
              let mediaID = autoAdvanceMediaID(for: slide)
        else { return }
        let slideID = slide.id
        let armedAt = Date()
        let poll = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.videoEndClearTick(slideID: slideID, mediaID: mediaID, fade: fade, armedAt: armedAt) }
        }
        RunLoop.main.add(poll, forMode: .common)
        videoEndClearPoll = poll
    }

    private func videoEndClearTick(slideID: String, mediaID: String, fade: Bool, armedAt: Date) {
        guard state.liveSlide?.slide.id == slideID,
              let layer = state.liveMedia.first(where: { $0.value.mediaId == mediaID })?.key
        else {
            // The slide moved on or its video went: nothing to take down.
            if Date().timeIntervalSince(armedAt) > Self.autoAdvanceWatchGraceSeconds {
                videoEndClearPoll?.invalidate()
                videoEndClearPoll = nil
            }
            return
        }
        guard let transport = render.media.transport(id: mediaID), !transport.isLooping,
              MediaTransportController.isFinished(transport, at: Date()) else { return }
        videoEndClearPoll?.invalidate()
        videoEndClearPoll = nil
        render.nextLiveTransitions[layer] = fade
            ? SceneTransition(kind: .dissolve, duration: 1.0) : SceneTransition(kind: .cut, duration: 0)
        state.clear(layer: layer, atHostTime: CACurrentMediaTime())
        apply()
    }

    /// The plan's Transition: its item, or its presentation however it's
    /// reached (its tile clicked in the grid, the Transition from another plan).
    private func isTransition(presentationID: String, contextID: String?) -> Bool {
        guard let serviceID = appModel.currentServiceID, let service = try? appModel.service(serviceID)
        else { return false }
        if let contextID, let item = service.items.first(where: { $0.id == contextID }) {
            return item.isTransition == true
        }
        return service.items.contains { $0.isTransition == true && $0.refId == presentationID }
    }

    /// The Transition's slide as it plays; stored that way too when it
    /// wasn't, so its tile and inspector show what plays.
    private func transitionSlide(_ slide: Slide, in presentation: Presentation) -> Slide {
        let played = TransitionPlayback.normalized(slide) { appModel.media($0)?.mediaKind == .video }
        if played != slide {
            let id = presentation.id
            appModel.updatePresentation(id) { deck in
                guard let index = deck.slides.firstIndex(where: { $0.id == played.id }) else { return }
                deck.slides[index].background = played.background
                deck.slides[index].autoAdvance = played.autoAdvance
            }
            DiagnosticsStore.shared.note(
                "transition.normalized",
                detail: "\(presentation.name): slide \(slide.name) plays its video once, in front, then moves on")
        }
        return played
    }

    private func autoAdvanceMediaID(for slide: Slide) -> String? {
        // The slide's video, in front or behind: a video dropped on as a
        // background and set to move on when it ends still moves on then
        // (a looping one after one play), rather than at once.
        if let background = slide.background, !background.mediaId.isEmpty,
           isForegroundVideo(background) || appModel.media(background.mediaId)?.mediaKind == .video {
            return background.mediaId
        }

        for object in slide.objects {
            guard let id = SlideSceneBuilder.fillMediaID(object),
                  let item = appModel.media(id),
                  item.mediaKind == .video
            else { continue }
            return id
        }
        return nil
    }

    private func isForegroundVideo(_ media: CueMedia) -> Bool {
        if let layer = media.layer { return layer == .videos }
        guard let item = appModel.media(media.mediaId)
        else { return false }
        return item.mediaKind == .video && item.classification != .background
    }

    private func autoAdvancePollTick() {
        guard let watch = autoAdvanceWatch,
              let live = state.liveSlide, live.slide.id == watch.slideID,
              let advance = effectiveAdvance(
                slide: live.slide, presentation: live.presentation)
        else { return cancelAutoAdvance() }
        let now = Date()
        let lead = MediaAutoAdvance.leadSeconds(fromDelay: advance.delaySeconds)
        if let transport = render.media.transport(id: watch.mediaID) {
            let ended: Bool
            if lead > 0, !transport.isLooping, transport.duration > 0 {

                let remaining = (transport.duration - transport.position(at: now))
                    / max(transport.rate, 0.01)
                // Scrubbed near the end while paused isn't the video ending.
                ended = !transport.parkedBySeek && MediaAutoAdvance.shouldPreFire(
                    remainingWallClock: remaining, delay: advance.delaySeconds
                )
            } else {

                ended = MediaTransportController.isFinished(transport, at: now)
                    || (transport.isLooping && transport.duration > 0
                        && now.timeIntervalSince(watch.armedAt) >= transport.duration - lead)
            }
            guard ended else { return }
        } else {
            guard now.timeIntervalSince(watch.armedAt) > Self.autoAdvanceWatchGraceSeconds
            else { return }
        }

        if autoAdvancePaused { return cancelAutoAdvance() }
        autoAdvancePoll?.invalidate()
        autoAdvancePoll = nil
        autoAdvanceWatch = nil
        if advance.delaySeconds <= 0 {

            fireAutoAdvance(from: watch.slideID)
        } else {
            scheduleAutoAdvanceDelay(advance.delaySeconds, from: watch.slideID)
        }
    }

    private func fireAutoAdvance(from slideID: String) {
        autoAdvanceTimer = nil
        clearAdvanceVisibility()

        guard let live = state.liveSlide, live.slide.id == slideID,
              let held = live.presentation
        else { return }

        if state.slideAdvanceCount > 0, state.slideStepsCompletedAt() == nil {
            autoAdvanceAwaitingSteps = slideID
            return
        }
        // The deck as it is now, not as it was when it went live: a slide
        // taken out (in the editor, the Pre-Service settings, on another
        // Mac) no longer comes round in the loop, and one added does.
        let presentation = appModel.presentation(held.id) ?? held
        let slides = SlideSceneBuilder.arrangedSlides(
            for: presentation, arrangementId: liveArrangementID
        )
        let ids = slides.map(\.id)
        if presentation != held, !ids.contains(slideID), let gone = liveOccurrence {
            // The live slide itself was taken out: the slide now in its
            // place comes next.
            let loops = effectiveAdvance(slide: live.slide, presentation: held)?.loopToStart ?? false
            let next = gone < slides.count ? gone : (loops && !slides.isEmpty ? 0 : nil)
            if let next {
                fire(slide: slides[next], in: presentation, arrangementId: liveArrangementID,
                     contextID: liveContextID, occurrence: next, autoAdvanced: true)
                return
            }
        }

        guard let current = (presentation != held
                ? LiveOccurrence.follow(slideID: slideID, from: liveOccurrence, in: ids) : nil)
                ?? liveOccurrence ?? slides.firstIndex(where: { $0.id == slideID })
        else { return }
        if let next = SlideSceneBuilder.autoAdvanceTarget(
            occurrence: current, count: slides.count,
            loopToStart: effectiveAdvance(
                slide: live.slide, presentation: presentation)?.loopToStart ?? false
        ), slides.indices.contains(next) {
            fire(
                slide: slides[next], in: presentation, arrangementId: liveArrangementID,
                contextID: liveContextID, occurrence: next, autoAdvanced: true
            )
            return
        }

        guard let contextID = liveContextID,
              let serviceID = appModel.currentServiceID,
              let service = try? appModel.service(serviceID),
              let itemIndex = service.items.firstIndex(where: { $0.id == contextID })
        else { return }
        fireNextServiceItem(after: contextID, in: service)
    }

    private func fireNextServiceItem(after itemID: String, in service: Service) {

        guard let next = ServiceRunOrder.nextFireable(in: appModel.fireableItems(service), after: itemID)
        else { return }
        // Out of the Transition, the message starts after any copy of the
        // bumper at its top, so the bumper doesn't play twice and sit on
        // its last frame.
        if let leaving = service.items.first(where: { $0.id == itemID }), leaving.isTransition == true,
           next.itemKind == .presentation, let transition = appModel.presentation(leaving.refId),
           let message = appModel.presentation(next.refId) {
            let videos = TransitionPlayback.videoIDs(of: transition) { appModel.media($0)?.mediaKind == .video }
            let slides = SlideSceneBuilder.arrangedSlides(for: message, arrangementId: next.arrangementId)
            if let start = TransitionPlayback.firstSlide(of: slides, skipping: videos), start > 0 {
                fire(slide: slides[start], in: message, arrangementId: next.arrangementId,
                     contextID: next.id, occurrence: start)
                return
            }
        }
        switch fireServiceItem(next) {
        case .fired, .decoding:
            return
        case .unresolvable:
            fireNextServiceItem(after: next.id, in: service)
        }
    }

    enum ServiceItemFireResult {
        case fired

        case decoding

        case unresolvable
    }

    @discardableResult
    func fireServiceItem(_ item: ServiceItem) -> ServiceItemFireResult {
        switch item.itemKind {
        case .presentation:
            guard let presentation = appModel.presentation(item.refId) else { return .decoding }
            let slides = SlideSceneBuilder.arrangedSlides(
                for: presentation, arrangementId: item.arrangementId
            )
            guard let first = slides.first else { return .unresolvable }
            fire(
                slide: first, in: presentation, arrangementId: item.arrangementId,
                contextID: item.id, occurrence: 0
            )
            return .fired
        case .media:
            guard let media = appModel.media(item.refId) else { return .unresolvable }
            // A file that hasn't reached this Mac can't play. Calling it
            // fired would leave a scheduled countdown or an auto-advance
            // waiting on a video that never starts; the operator is told
            // and the caller can skip it.
            guard !appModel.isMediaFileMissing(media) else {
                mediaFileMissing(media)
                return .unresolvable
            }
            fire(mediaItem: media, context: .serviceItem(id: item.id))
            return .fired
        default:
            return .unresolvable
        }
    }

    private var mediaAdvanceTimer: Timer?
    private var mediaAdvancePoll: Timer?
    private var mediaAdvanceWatch: (serviceItemID: String, mediaID: String, armedAt: Date, countdown: Bool)?

    private func cancelMediaAdvance() {
        mediaAdvanceTimer?.invalidate()
        mediaAdvanceTimer = nil
        mediaAdvancePoll?.invalidate()
        mediaAdvancePoll = nil
        mediaAdvanceWatch = nil
        // The countdown and pause are shared with a slide's own timing;
        // they are cleared only when they belong to the media's advance.
        // A slide waiting on its video (the poll) sets no context.
        switch advanceTimedContext {
        case .mediaItem:
            clearAdvanceVisibility()
        case .slide:
            break
        case nil:
            if autoAdvanceTimer == nil, autoAdvancePoll == nil { clearAdvanceVisibility() }
        }
    }

    private func armMediaAdvance(for item: MediaItem, serviceItemID: String, countdown: Bool) {
        cancelMediaAdvance()
        // Next Item when the video ends (a video's default, and always the
        // countdown's) is an after-playback advance.
        guard let advance = item.planAdvance(asCountdown: countdown) else { return }
        if advance.afterPlayback ?? false, item.mediaKind == .video {
            mediaAdvanceWatch = (serviceItemID, item.id, Date(), countdown)
            autoAdvancePending = AutoAdvancePending(
                mediaID: item.id, delaySeconds: advance.delaySeconds
            )
            let poll = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.mediaAdvancePollTick() }
            }
            RunLoop.main.add(poll, forMode: .common)
            mediaAdvancePoll = poll
            return
        }

        scheduleMediaAdvanceDelay(advance.delaySeconds, from: serviceItemID, mediaID: item.id)
    }

    private func scheduleMediaAdvanceDelay(_ seconds: Double, from serviceItemID: String, mediaID: String) {
        let delay = max(seconds, 0.1)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.fireMediaAdvance(from: serviceItemID, mediaID: mediaID)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        mediaAdvanceTimer = timer
        autoAdvancePending = AutoAdvancePending(firesAt: Date().addingTimeInterval(delay))
        if autoAdvanceTotalSeconds == nil { autoAdvanceTotalSeconds = delay }
        advanceTimedContext = .mediaItem(serviceItemID: serviceItemID, mediaID: mediaID)
    }

    private func mediaAdvancePollTick() {
        guard let watch = mediaAdvanceWatch,
              isMediaLive(watch.mediaID),
              let watched = appModel.media(watch.mediaID),
              let advance = watched.planAdvance(asCountdown: watch.countdown)
        else { return cancelMediaAdvance() }
        let now = Date()
        let lead = MediaAutoAdvance.leadSeconds(fromDelay: advance.delaySeconds)
        if let transport = render.media.transport(id: watch.mediaID) {
            let ended: Bool
            if lead > 0, !transport.isLooping, transport.duration > 0 {

                let remaining = (transport.duration - transport.position(at: now))
                    / max(transport.rate, 0.01)
                // Scrubbed near the end while paused isn't the video ending.
                ended = !transport.parkedBySeek && MediaAutoAdvance.shouldPreFire(
                    remainingWallClock: remaining, delay: advance.delaySeconds
                )
            } else {

                ended = MediaTransportController.isFinished(transport, at: now)
                    || (transport.isLooping && transport.duration > 0
                        && now.timeIntervalSince(watch.armedAt) >= transport.duration - lead)
            }
            guard ended else { return }
        } else {
            guard now.timeIntervalSince(watch.armedAt) > Self.autoAdvanceWatchGraceSeconds
            else { return }
        }

        if autoAdvancePaused { return cancelMediaAdvance() }
        let serviceItemID = watch.serviceItemID
        let mediaID = watch.mediaID
        mediaAdvancePoll?.invalidate()
        mediaAdvancePoll = nil
        mediaAdvanceWatch = nil
        if advance.delaySeconds <= 0 {
            fireMediaAdvance(from: serviceItemID, mediaID: mediaID)
        } else {
            scheduleMediaAdvanceDelay(advance.delaySeconds, from: serviceItemID, mediaID: mediaID)
        }
    }

    private func fireMediaAdvance(from serviceItemID: String, mediaID: String) {
        mediaAdvanceTimer = nil
        clearAdvanceVisibility()

        guard isMediaLive(mediaID),
              let serviceID = appModel.currentServiceID,
              let service = try? appModel.service(serviceID),
              service.items.contains(where: { $0.id == serviceItemID })
        else { return }
        fireNextServiceItem(after: serviceItemID, in: service)
    }

    private func resolvedLoops(override: Bool?, mediaID: String) -> Bool {
        override ?? (appModel.media(mediaID)?.playsLooping ?? true)
    }

    private func restart(mediaID: String) {
        guard !mediaID.isEmpty,
              render.media.transport(id: mediaID) != nil
        else { return }
        render.media.seek(id: mediaID, to: 0, precise: true)
        render.media.resume(id: mediaID)
        media.refresh()
    }

    func fire(overlay: Overlay) {
        state.fire(overlay: overlay, atHostTime: CACurrentMediaTime())
        apply()

        for object in overlay.objects.map(SlideObjectNormalization.normalized) {
            if let id = SlideSceneBuilder.fillMediaID(object),
               !resolvedLoops(override: object.fill?.loops, mediaID: id) {
                restart(mediaID: id)
            }
        }
        appModel.markUsed(overlay.id)
    }

    enum MediaFireContext {

        case direct

        case playlistWalk

        case serviceItem(id: String)
    }

    @discardableResult
    func fire(
        mediaItem: MediaItem, loopsOverride: Bool? = nil,
        context: MediaFireContext = .direct
    ) -> LayerKind {

        let layer = SlideSceneBuilder.layerKind(CueMedia.dropped(for: mediaItem).layer)

        guard !appModel.isMediaFileMissing(mediaItem) else {
            mediaFileMissing(mediaItem)
            return layer
        }

        let contextID: String? = if case .serviceItem(let id) = context { id } else { nil }
        endedPlanMediaItemID = nil
        if let contextID {
            mediaFireContexts[mediaItem.id] = contextID
        } else {
            mediaFireContexts[mediaItem.id] = nil
        }

        // The plan's countdown plays once and then moves the plan on,
        // whatever the video is set to elsewhere.
        let countdown = contextID.map(isCountdownItem) ?? false
        // A plan's own video item (the countdown above all, whose time left
        // is the time to the service) shows on the stage as a video, and so
        // does a video put up by hand outside the announcements. Only a
        // video fired during the announcements leaves the stage alone.
        let setup = ShowSetup.shared
        if contextID != nil || setup.stageMode != .announcements, setup.stageHoldsThroughVideos {
            setup.stageHoldsThroughVideos = false
        }
        // A plan video after the announcements ends them, like any other
        // item: their layout and timer don't stay up behind it.
        if contextID != nil, setup.stageFollowsItems, setup.stageMode == .announcements {
            setup.stageMode = .worship
        }
        let loops: Bool? = countdown && mediaItem.mediaKind == .video ? false : loopsOverride
        let playsOnce = mediaItem.mediaKind == .video && !(loops ?? mediaItem.playsLooping)

        // A plan's video that plays once (its countdown above all) takes
        // the screens from the slides: left running, the looping pre-service
        // slideshow's next advance would land over it and call off its move
        // to the next item.
        if contextID != nil, playsOnce {
            cancelAutoAdvance()
            if state.liveSlide != nil { clear(layer: .slide) }
        }

        if let own = RenderContext.sceneTransition(from: mediaItem.transition) {
            render.nextLiveTransitions[layer] = own
        }
        state.fire(
            media: CueMedia(
                mediaId: mediaItem.id, loops: loops,
                classification: mediaItem.classification, scaleMode: mediaItem.scaleMode),
            on: layer)
        apply()

        // A video that plays once starts from the top even when it's filed
        // as a background (as imports are): the countdown played at the
        // service before would otherwise come back already finished.
        if mediaItem.classification != .background || playsOnce {
            restart(mediaID: mediaItem.id)
        }

        if let contextID {
            planItemWentLive(contextID, ownActions: mediaItem.actions ?? [])
        }
        actionRouter?.mediaDidFire(mediaItem, on: layer)
        switch context {
        case .direct: cancelMediaAdvance()
        case .playlistWalk: break
        case .serviceItem(let id):
            armMediaAdvance(for: mediaItem, serviceItemID: id, countdown: countdown)
            serviceTracking?.noteItemFired(serviceItemID: id)
        }
        armMediaEnd(mediaItem, on: layer, playsOnce: playsOnce, countdown: countdown)
        // The countdown opens a service, scheduled or played by hand: the
        // Sermon timer is made ready for it (unless a sermon is still going).
        if countdown { sermonTimerAtServiceStart("countdown started") }
        if playsOnce {
            screenVideoID = mediaItem.id
            actionRouter?.videoStarted(mediaItem.id)
        }
        appModel.markUsed(mediaItem.id)
        return layer
    }

    // MARK: A video on the screens

    /// The video media item playing once on the audience screen. While it
    /// plays the livestream carries it full screen (the stage shows it with
    /// the time left on its own, from the transport); once it's over the
    /// stream goes clear until the next slide.
    private(set) var screenVideoID: String?

    /// Ended, held on its last frame, cleared or replaced: the video's hold
    /// on the stream is over. Nothing else about the screens is touched, so
    /// the stage and every timer carry on as they were.
    private func screenVideoEnded() {
        guard let id = screenVideoID else { return }
        screenVideoID = nil
        actionRouter?.videoEnded(id)
    }

    /// After every change on air: the video is over once it isn't live.
    private func syncScreenVideo() {
        if let id = screenVideoID, !isMediaLive(id) { screenVideoEnded() }
    }

    /// Whether a plan item is the current plan's countdown.
    private func isCountdownItem(_ serviceItemID: String) -> Bool {
        guard let planID = appModel.currentServiceID,
              let plan = appModel.resident.services.value(planID)
        else { return false }
        return plan.items.contains { $0.id == serviceItemID && $0.isCountdown == true }
    }

    // MARK: Lights follow the service

    /// The plan item (or pre-service deck) that last went live on the
    /// screens. Its cue and macros go once per item, not on every slide of
    /// it, and again only once another item has gone live. Only a slide or
    /// video landing moves it; a header click doesn't, so clicking one never
    /// re-runs the live item's macros.
    private var liveItem = LiveItemTracker()

    /// A plan item's slide or video went live. Returns false when `itemID`
    /// isn't an item of the current plan (a library deck fired by its own
    /// id). The first time, Prism gets the item's position cue, then the
    /// item's own macros run — whether or not the lights follow the
    /// service. When those macros, or the slide's or video's own actions
    /// (`ownActions`), already cue a Prism scene, that cue is the
    /// operator's choice and the position cue stays quiet rather than
    /// flashing one scene before the other.
    @discardableResult
    private func planItemWentLive(_ itemID: String, ownActions: [SlideAction] = []) -> Bool {
        guard let serviceID = appModel.currentServiceID,
              let service = try? appModel.service(serviceID),
              let item = service.items.first(where: { $0.id == itemID }), item.itemKind != .header
        else { return false }
        let previous = liveItem.current
        guard liveItem.wentLive(itemID) else { return true }
        standingItemWentLive(item, in: service, previous: previous)
        let macros = item.actions ?? []
        if PrismLink.shared.followsService,
           let position = ServiceLighting.positions(in: service, model: appModel)[itemID],
           !PrismScenes.cuesPrism(
               ownActions + macros, combo: { try? self.appModel.actionCombo($0).actions }) {
            sendLightingCue(position)
        }
        if !macros.isEmpty {
            DiagnosticsStore.shared.note("actions.planItem", detail: item.name)
            actionRouter?.execute(macros)
        }
        return true
    }

    /// A header clicked while presenting: Prism gets the header's scene
    /// (Baptism, Communion…) before anything under it goes up. Nothing else
    /// happens — the live item stays the live item, and its macros don't run
    /// again.
    func headerClicked(_ headerID: String) {
        guard PrismLink.shared.followsService,
              let serviceID = appModel.currentServiceID,
              let service = try? appModel.service(serviceID),
              service.items.first(where: { $0.id == headerID })?.itemKind == .header,
              let position = ServiceLighting.positions(in: service, model: appModel)[headerID]
        else { return }
        sendLightingCue(position)
    }

    // MARK: The walkout and worship starting again

    private var walkoutReturn: Task<Void, Never>?

    /// A plan item newly live. The Walkout arms the return to the
    /// pre-service slides; anything else calls it off. A song before the
    /// message sets the Sermon timer back for the service that's starting
    /// (SermonTimerReset.decideOnWorship).
    private func standingItemWentLive(_ item: ServiceItem, in service: Service, previous: String?) {
        walkoutReturn?.cancel()
        walkoutReturn = nil
        if item.isWalkout == true { armWalkoutReturn(itemID: item.id) }

        let positions = ServiceLighting.positions(in: service, model: appModel)
        // The Closing Song, whichever song is in it: the message is over,
        // so the Sermon timer goes back to its full length, stopped, ready
        // for the next service. Every time it goes up.
        if StandingItems.isClosingSong(item, in: service.items, position: positions[item.id]) {
            resetSermonTimer(to: sermonLength)
            DiagnosticsStore.shared.note("sermonTimer.resetAtClosingSong", detail: item.name)
            return
        }
        guard case .song = positions[item.id] else { return }
        let messageID = StandingItems.messageItemID(in: service, positions: positions)
        let index = { (id: String?) in id.flatMap { id in service.items.firstIndex { $0.id == id } } }
        let songIsBeforeMessage = messageID != nil && (index(item.id) ?? .max) < (index(messageID) ?? .min)
        let cameFrom = previous.flatMap { id in service.items.first { $0.id == id } }
        let cameFromMessage = cameFrom.map { $0.id == messageID || $0.isTransition == true } ?? false
        sermonTimerAtWorship(songIsBeforeMessage: songIsBeforeMessage, cameFromMessage: cameFromMessage)
    }

    private func sermonTimerAtWorship(songIsBeforeMessage: Bool, cameFromMessage: Bool) {
        guard sermonTimerResetsAtServiceStart else { return }
        let now = Date()
        let length = sermonLength
        let timerState = sermonTimer.map {
            SermonTimerReset.TimerState(
                isRunning: $0.isRunning, remaining: $0.value(at: now),
                elapsed: $0.elapsed(at: now), duration: $0.durationSeconds)
        }
        switch SermonTimerReset.decideOnWorship(
            timerState, length: length, songIsBeforeMessage: songIsBeforeMessage, cameFromMessage: cameFromMessage) {
        case .reset:
            resetSermonTimer(to: length)
            DiagnosticsStore.shared.note("sermonTimer.resetAtWorship")
        case .ready:
            break
        case .skip(let why):
            if songIsBeforeMessage { DiagnosticsStore.shared.note("sermonTimer.resetSkipped", detail: why) }
        }
    }

    private func armWalkoutReturn(itemID: String) {
        let minutes = StandingItems.walkoutReturnMinutes(appModel.slideBuilding.serviceDay)
        walkoutReturn = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(minutes * 60))
            guard let self, !Task.isCancelled else { return }
            self.walkoutReturn = nil
            self.returnFromWalkout(itemID: itemID)
        }
    }

    private func returnFromWalkout(itemID: String) {
        let stillLive = liveItem.current == itemID
            && (liveContextID == itemID || mediaFireContexts.contains { $0.value == itemID && isMediaLive($0.key) })
        let now = Date()
        let nextCountdown = appModel.residentScheduleTriggers
            .filter { $0.archived != true && $0.notes?.hasPrefix(ServiceCountdown.triggerNotePrefix) == true }
            .compactMap { ServiceCountdown.startDate(of: $0) }
            .filter { $0 >= now }
            .min()
        switch WalkoutReturn.decide(
            walkoutStillLive: stillLive, runsService: ServiceStation.runsService, now: now, nextCountdown: nextCountdown) {
        case .skip(let why):
            DiagnosticsStore.shared.note("walkout.returnSkipped", detail: why)
        case .returnToPreService:
            DiagnosticsStore.shared.note("walkout.returnToPreService")
            let plan = appModel.currentServiceID.flatMap { appModel.resident.services.value($0) }
            if let item = plan.flatMap(PreServiceSlides.item(in:)), !item.refId.isEmpty,
               fireServiceItem(item) == .fired {
                return
            }
            if let id = appModel.preServiceSlideshowID(), let deck = appModel.presentation(id),
               let first = SlideSceneBuilder.arrangedSlides(for: deck, arrangementId: nil).first {
                fire(slide: first, in: deck, contextID: deck.id, occurrence: 0)
            }
        }
    }

    /// The walk-in slideshow put up on its own (Service Day's restart, the
    /// library grid, the Local API) still sets the walk-in scene.
    private func preServiceWentLive(_ presentation: Presentation) {
        guard ServiceLighting.isPreService(
                presentation, preServiceID: appModel.slideBuilding.serviceDay?.preServicePresentationId),
              liveItem.wentLive(LiveItemTracker.preServiceKey(presentation.id)),
              PrismLink.shared.followsService
        else { return }
        sendLightingCue(.walkIn)
    }

    private func sendLightingCue(_ position: ServicePosition) {
        guard let note = LightingCueTable.note(for: position, in: ServiceLighting.table(appModel)) else { return }
        DiagnosticsStore.shared.note("prism.position", detail: "\(position.title) note \(note)")
        PrismLink.shared.sendCue(note: note)
    }

    // MARK: What's on the screens, for the pre-service restart

    /// The videos playing on the audience screen now: ones put up on their
    /// own, the live slide's background, and videos inside the slide. A
    /// looping background doesn't count (see PreServiceGuard).
    func playingVideoIDs(at date: Date = Date()) -> [String] {
        var candidates = state.liveMedia.map { (id: $0.value.mediaId, foreground: $0.key == .videos) }
        if let live = state.liveSlide {
            if let background = SlideSceneBuilder.effectiveBackground(
                slide: live.slide, presentation: live.presentation, arrangementId: live.arrangementId) {
                candidates.append((id: background.mediaId, foreground: false))
            }
            for object in live.slide.objects.map(SlideObjectNormalization.normalized) {
                if let id = SlideSceneBuilder.fillMediaID(object) { candidates.append((id: id, foreground: false)) }
            }
        }
        var seen = Set<String>()
        return candidates.compactMap { candidate in
            guard !candidate.id.isEmpty, seen.insert(candidate.id).inserted,
                  let transport = render.media.transport(id: candidate.id)
            else { return nil }
            let playing = transport.isPlaying && !MediaTransportController.isFinished(transport, at: date)
            return PreServiceGuard.countsAsPlaying(
                isPlaying: playing, isLooping: transport.isLooping, foreground: candidate.foreground)
                ? candidate.id : nil
        }
    }

    /// Something up besides slides and backgrounds: a picture or video put
    /// up on its own (one held on its last frame too), or a camera. A
    /// looping video or a picture on the background layer doesn't count.
    var otherMediaIsUp: Bool {
        state.liveMedia.contains { layer, cue in
            guard layer == .loopingVideos else { return true }
            guard let transport = render.media.transport(id: cue.mediaId) else { return false }
            return !transport.isLooping
        }
    }

    // MARK: Screen defaults for what goes live

    /// A song (or anything filed as worship) puts the stage on Worship (chords, current and next slide, key,
    /// time); the message puts it on Message (sermon timer and clock) and
    /// starts the sermon timer. A presentation's own stage layout or
    /// livestream theme wins.
    /// Whether this presentation keeps the stage on its layout while its
    /// own videos play: the walk-in slideshow while the stage is on Before
    /// Service, and announcements while it is on Announcements.
    private func holdsStageThroughVideos(_ presentation: Presentation, contextID: String?) -> Bool {
        switch ShowSetup.shared.stageMode {
        case .announcements:
            return PresentationTypes.category(of: presentation) == PresentationTypes.announcements
        case .preService:
            return isPreServiceSlideshow(presentation, contextID: contextID)
        case .worship, .message, .mirror:
            return false
        }
    }

    /// The walk-in slideshow: the plan's pre-service item, Service Day's
    /// slideshow, or a looping deck named pre-service or walk-in.
    private func isPreServiceSlideshow(_ presentation: Presentation, contextID: String?) -> Bool {
        let plan = appModel.currentServiceID.flatMap { appModel.resident.services.value($0) }
        let item = contextID.flatMap { id in plan?.items.first { $0.id == id } }
        return item?.isPreService == true || ServiceLighting.isPreService(
            presentation, preServiceID: appModel.slideBuilding.serviceDay?.preServicePresentationId)
    }

    /// Whether a presentation going up is the plan's message: filed as a
    /// message, named as the plan's message, or the slides of the item
    /// Shepherd planned as the message (`PlanMessage.plannedItemIndex`),
    /// which may be a plain presentation nobody filed as one.
    func isMessage(_ presentation: Presentation, contextID: String? = nil) -> Bool {
        let category = PresentationTypes.category(of: presentation)
        if category == PresentationTypes.sermon { return true }
        guard category == nil,
              let plan = appModel.currentServiceID.flatMap({ appModel.resident.services.value($0) })
        else { return false }
        if plan.messagePresentationId == presentation.id { return true }
        guard let index = PlanMessage.plannedItemIndex(in: plan) else { return false }
        let item = plan.items[index]
        return item.refId == presentation.id && (contextID == nil || contextID == item.id)
    }

    private func applyScreenDefaults(for presentation: Presentation, contextID: String?) {
        let setup = ShowSetup.shared
        setup.stageLayoutOverride = presentation.stageLayoutId
        setup.streamThemeOverride = presentation.streamThemeId
        // The walk-in slideshow is always full screen on the livestream,
        // every slide, also one added since that never had its Livestream
        // set: a bare camera between promos reads as a broken stream.
        setup.streamFullScreenDeck = presentation.streamFullScreen == true
            || isPreServiceSlideshow(presentation, contextID: contextID)
        let isMessage = isMessage(presentation, contextID: contextID)
        let isAnnouncements = PresentationTypes.category(of: presentation) == PresentationTypes.announcements
        if isAnnouncements { startAnnouncementsTimer() }
        // Anything else going up ends the announcements, also when it has a
        // stage layout of its own (which the guard below leaves to itself):
        // their layout and timer don't stay up over it. A song or the
        // message then sets its own mode below.
        if !isAnnouncements, setup.stageFollowsItems, setup.stageMode == .announcements {
            setup.stageMode = .worship
        }
        guard setup.stageFollowsItems, presentation.stageLayoutId == nil, setup.stageMode != .mirror else {
            if isMessage { startSermonTimer(for: presentation) }
            return
        }
        if isMessage {
            setup.stageMode = .message
            startSermonTimer(for: presentation)
        } else if isAnnouncements {
            setup.stageMode = .announcements
        } else if PresentationTypes.category(of: presentation) == PresentationTypes.worship {
            // Songs, and songs imported from ProPresenter (filed as worship).
            setup.stageMode = .worship
        }
    }

    /// The pre-service slideshow, the walkout, or the plan's final slide
    /// (where one service ends and the next one's walk-in begins) puts the
    /// stage on Before Service: the countdown to the next service's start.
    /// Any other slide takes it back off; songs and the message have already
    /// set their own mode by then.
    private func followBeforeService(
        slide: Slide, in presentation: Presentation, arrangementId: String?, contextID: String?,
        occurrence: Int?
    ) {
        let setup = ShowSetup.shared
        guard setup.stageFollowsItems, presentation.stageLayoutId == nil, setup.stageMode != .mirror else { return }
        let plan = appModel.currentServiceID.flatMap { appModel.resident.services.value($0) }
        // The walk-in slideshow put up on its own (Service Day's restart, the
        // library grid, the Local API) carries no plan item, and its every
        // auto-advance would otherwise take the stage back to Worship.
        let day = appModel.slideBuilding.serviceDay
        let before = BeforeServiceStage.applies(
            slideshow: ServiceLighting.isPreService(presentation, preServiceID: day?.preServicePresentationId),
            item: contextID.flatMap { id in plan?.items.first { $0.id == id } },
            presentationID: presentation.id, walkoutDeckID: day?.walkoutPresentationId,
            endOfPlan: { () -> Bool in
                guard let plan,
                      let last = appModel.fireableItems(plan).last(where: { $0.itemKind == .presentation }),
                      last.refId == presentation.id,
                      // The pastor preaches over the message's last slide,
                      // so a plan that ends on the message keeps the
                      // Message stage until the walk-in or the next item.
                      !isMessage(presentation, contextID: contextID)
                else { return false }
                let slides = SlideSceneBuilder.arrangedSlides(
                    for: presentation, arrangementId: arrangementId ?? last.arrangementId)
                return SlideSceneBuilder.isLastArranged(slideID: slide.id, occurrence: occurrence, in: slides)
            }())
        if before {
            if setup.stageMode != .preService { setup.stageMode = .preService }
        } else if setup.stageMode == .preService {
            setup.stageMode = isMessage(presentation, contextID: contextID) ? .message : .worship
        }
    }

    // MARK: The sermon timer

    /// The Sermon countdown, if there is one.
    var sermonTimer: TimerSnapshot? {
        SermonTimer.find(in: timers.timers, id: \.id, name: \.name)
    }

    /// The Sermon countdown's id, made (stopped, at `seconds`) when there
    /// isn't one, so the Message layout and the Screens column always have it.
    @discardableResult
    func ensureSermonTimer(seconds: Double = SermonTimer.defaultSeconds) -> String {
        if let id = sermonTimer?.id { return id }
        return timers.addCountdown(id: SermonTimer.id, name: SermonTimer.name, seconds: seconds)
    }

    /// Whether the current plan is a Wednesday night, whose message runs
    /// 30 minutes rather than 40.
    var currentPlanIsMidweek: Bool {
        SermonTimer.isMidweek(
            appModel.currentServiceID.flatMap { appModel.resident.services.value($0) },
            midweekServiceType: ShepherdSync.shared.midweekServiceType)
    }

    /// The message's length: the live message's, else the current plan's
    /// message's, else 40 minutes (30 on a Wednesday night).
    var sermonLength: Double {
        let midweek = currentPlanIsMidweek
        if let live = state.liveSlide?.presentation, isMessage(live) {
            return SermonTimer.seconds(for: live, midweek: midweek)
        }
        guard let planID = appModel.currentServiceID,
              let plan = appModel.resident.services.value(planID),
              let index = PlanMessage.itemIndex(in: plan, isSermon: { id in
                  appModel.presentation(id).map { PresentationTypes.category(of: $0) == PresentationTypes.sermon } == true
              })
        else { return SermonTimer.seconds(for: nil, midweek: midweek) }
        return SermonTimer.seconds(for: appModel.presentation(plan.items[index].refId), midweek: midweek)
    }

    /// One "Sermon" countdown, set to the message's length (40 minutes unless
    /// it says otherwise), counting on past 0:00 into red. One already
    /// running is left alone, so going back to the message within a service
    /// doesn't restart it; one left running from the service before starts
    /// again.
    private func startSermonTimer(for presentation: Presentation) {
        let seconds = SermonTimer.seconds(for: presentation, midweek: currentPlanIsMidweek)
        let id = ensureSermonTimer(seconds: seconds)
        if let timer = timers.snapshot(id: id), timer.isRunning {
            let now = Date()
            guard SermonTimer.restartsWhenMessageGoesLive(
                elapsed: timer.elapsed(at: now), remaining: timer.value(at: now), duration: timer.durationSeconds)
            else { return }
            DiagnosticsStore.shared.note("sermonTimer.restarted", detail: "still running from an earlier service")
        }
        timers.setDuration(id: id, seconds: seconds)
        timers.setKeepsCountingAfterZero(id: id, true)
        timers.reset(id: id)
        timers.start(id: id)
    }

    /// The announcements' 90 seconds, from the top each time they go up.
    private func startAnnouncementsTimer() {
        let id = timers.snapshot(id: AnnouncementsTimer.id)?.id
            ?? timers.addCountdown(id: AnnouncementsTimer.id, name: AnnouncementsTimer.name, seconds: AnnouncementsTimer.seconds)
        timers.setDuration(id: id, seconds: AnnouncementsTimer.seconds)
        timers.setKeepsCountingAfterZero(id: id, true)
        timers.reset(id: id)
        timers.start(id: id)
    }

    func toggleSermonTimer() {
        let id = ensureSermonTimer(seconds: sermonLength)
        timers.setKeepsCountingAfterZero(id: id, true)
        timers.toggle(id: id)
    }

    /// Runs the Sermon timer from where it is; nothing when it's running.
    func startSermonTimer() {
        let id = ensureSermonTimer(seconds: sermonLength)
        timers.setKeepsCountingAfterZero(id: id, true)
        timers.start(id: id)
    }

    func pauseSermonTimer() {
        timers.pause(id: ensureSermonTimer(seconds: sermonLength))
    }

    /// Back to the message's full length (or `seconds`), stopped: minutes
    /// nudged on or off go too.
    func resetSermonTimer(to seconds: Double? = nil) {
        let seconds = seconds ?? sermonLength
        let id = ensureSermonTimer(seconds: seconds)
        timers.reset(id: id)
        timers.setDuration(id: id, seconds: seconds)
    }

    /// Any timer's Reset, from a key, the remote, MIDI or an action. The
    /// Sermon timer's goes back to the message's length too, as its own
    /// Reset button does; the others only start over.
    func resetTimer(id: String) {
        if id == sermonTimer?.id {
            resetSermonTimer()
        } else {
            timers.reset(id: id)
        }
    }

    // MARK: The sermon timer at service start

    /// Whether each service's start sets the Sermon timer back (see
    /// SermonTimerAutoReset). On unless turned off on this Mac.
    var sermonTimerResetsAtServiceStart: Bool =
        UserDefaults.standard.object(forKey: SermonTimerAutoReset.enabledKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(sermonTimerResetsAtServiceStart, forKey: SermonTimerAutoReset.enabledKey)
            DiagnosticsStore.shared.note(
                "sermonTimer.resetsAtServiceStart", detail: sermonTimerResetsAtServiceStart ? "on" : "off")
        }
    }

    /// When the next service starts and the timer is set back, for a
    /// readout; nil when there's none today, or it's off.
    var nextSermonTimerReset: Date?

    /// Today's next service (its time, and its countdown's start when one
    /// is scheduled), for the Until Countdown timer; nil when there is none
    /// left today.
    var nextService: SermonTimerReset.Service?

    /// The service start the Before Service stage counts down to (see
    /// ServiceStartClock); nil when there is none left today.
    var stageServiceTime: Date?

    /// A service is starting: sets the Sermon timer back unless a sermon is
    /// still going. `reason` is for Diagnostics.
    func sermonTimerAtServiceStart(_ reason: String) {
        guard sermonTimerResetsAtServiceStart else { return }
        let now = Date()
        let length = sermonLength
        let timerState = sermonTimer.map {
            SermonTimerReset.TimerState(
                isRunning: $0.isRunning, remaining: $0.value(at: now),
                elapsed: $0.elapsed(at: now), duration: $0.durationSeconds)
        }
        let messageIsLive = state.liveSlide?.presentation.map { isMessage($0) } ?? false
        switch SermonTimerReset.decide(timerState, length: length, messageIsLive: messageIsLive) {
        case .reset:
            resetSermonTimer(to: length)
            DiagnosticsStore.shared.note("sermonTimer.resetAtServiceStart", detail: reason)
        case .ready:
            break
        case .skip(let why):
            DiagnosticsStore.shared.note("sermonTimer.resetSkipped", detail: "\(reason) — \(why)")
        }
    }

    /// A minute more or less, running or not: only the length moves, so the
    /// stage shows the change at once and nothing restarts.
    func adjustSermonTimer(byMinutes minutes: Int) {
        let id = ensureSermonTimer(seconds: sermonLength)
        guard let timer = timers.snapshot(id: id) else { return }
        timers.adjustDuration(
            id: id, seconds: SermonTimer.adjusted(duration: timer.durationSeconds, byMinutes: minutes))
    }

    /// Shows exactly this many minutes now, and keeps running if it was.
    func setSermonTimer(minutes: Int) {
        let id = ensureSermonTimer(seconds: SermonTimer.seconds(minutes: minutes))
        timers.setDuration(id: id, seconds: SermonTimer.seconds(minutes: minutes))
    }

    // MARK: When a video ends

    private var mediaEndPoll: Timer?

    /// Watches a video that plays once until it finishes. Finishing ends its
    /// hold on the livestream; Stop and Fade to Black then take it down, Hold
    /// leaves its last frame up, and Next is the plan's after-playback
    /// advance. Firing something that isn't such a video leaves the watch
    /// running: it ends itself once its video is off the screen.
    private func armMediaEnd(_ item: MediaItem, on layer: LayerKind, playsOnce: Bool, countdown: Bool = false) {
        guard playsOnce else { return }
        mediaEndPoll?.invalidate()
        mediaEndPoll = nil
        let id = item.id
        // The countdown is never taken down at zero: the plan's next item
        // replaces it.
        let action: MediaEndAction? = countdown ? .next : item.resolvedEndAction
        let poll = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.mediaEndTick(id: id, layer: layer, action: action) }
        }
        RunLoop.main.add(poll, forMode: .common)
        mediaEndPoll = poll
    }

    private func mediaEndTick(id: String, layer: LayerKind, action: MediaEndAction?) {
        guard state.liveMedia[layer]?.mediaId == id else {
            // Cleared or replaced: apply() already ended its hold.
            mediaEndPoll?.invalidate()
            mediaEndPoll = nil
            if takeoverMediaID == id { takeoverMediaID = nil }
            return
        }
        guard let transport = render.media.transport(id: id), !transport.isLooping,
              MediaTransportController.isFinished(transport, at: Date()) else { return }
        mediaEndPoll?.invalidate()
        mediaEndPoll = nil
        if screenVideoID == id { screenVideoEnded() }
        // A double-clicked video ran out: the stage shows the time until
        // the next thing goes up (StageLayouts.clockID).
        if takeoverMediaID == id {
            takeoverMediaID = nil
            ShowSetup.shared.stageLayoutOverride = StageLayouts.clockID
        }
        guard action == .stop || action == .fadeToBlack else { return }
        endedPlanMediaItemID = mediaFireContexts[id]
        state.clear(layer: layer, atHostTime: CACurrentMediaTime())
        render.nextLiveTransitions[layer] = action == .fadeToBlack
            ? SceneTransition(kind: .dissolve, duration: 1.0)
            : SceneTransition(kind: .cut, duration: 0)
        apply()
    }

    // MARK: Taking over the screens

    /// The video double-clicked in the media bin, while it plays.
    private(set) var takeoverMediaID: String?

    /// A video or picture double-clicked in the media bin takes over every
    /// screen: the slides and every other picture come down, and it goes up
    /// in front, on the audience screens and the side TVs.
    ///
    /// - A video that plays once: the livestream shows it full screen while
    ///   it plays and nothing over the camera after (StreamRouter); the
    ///   stage shows it with the time left (the Video layout). At its end it
    ///   fades to black and the stage shows the clock, until the next thing
    ///   goes up.
    /// - A picture or a looping video stays up; the livestream shows it
    ///   full screen until the next plan item.
    ///
    /// Alerts and music are left as they are.
    func takeOver(mediaItem: MediaItem) {
        guard !appModel.isMediaFileMissing(mediaItem) else {
            mediaFileMissing(mediaItem)
            return
        }
        cancelAutoAdvance()
        settlePending()
        let visual: [LayerKind] = [.slide, .loopingVideos, .stillGraphics, .videos, .videoInput]
        stashExitTransition(for: visual)
        let now = CACurrentMediaTime()
        for layer in visual { state.clear(layer: layer, atHostTime: now) }
        if state.liveSlide == nil {
            setLivePlace(nil, nil)
            refreshNextSlide()
        }

        var item = mediaItem
        item.classification = .foreground
        let playsOnce = item.mediaKind == .video && !item.playsLooping
        if playsOnce { item.endAction = .fadeToBlack }
        let setup = ShowSetup.shared
        setup.stageHoldsThroughVideos = false
        setup.stageLayoutOverride = nil
        takeoverMediaID = playsOnce ? item.id : nil
        fire(mediaItem: item, loopsOverride: playsOnce ? false : nil)
        if !playsOnce { setup.streamMode = .fullScreen }
        DiagnosticsStore.shared.note("media.takeover", detail: mediaItem.name)
    }

    func dismissOverlay(id: String) {
        state.dismissOverlay(id: id, atHostTime: CACurrentMediaTime())
        apply()
    }

    func dismissAllOverlays() {
        let now = CACurrentMediaTime()
        for overlay in state.liveOverlays {
            state.dismissOverlay(id: overlay.id, atHostTime: now)
        }
        apply()
    }

    func fire(liveInputKind: CaptureSourceKind, sourceId: String, on layer: LayerKind = .videoInput) {
        let engineID = "input::\(liveInputKind.rawValue)::\(sourceId)"
        state.fire(media: CueMedia(mediaId: engineID), on: layer)
        apply()
    }

    func fire(liveInputId: String, on layer: LayerKind = .videoInput) {
        state.fire(
            media: CueMedia(mediaId: VideoInputInventory.engineIDPrefix + liveInputId),
            on: layer)
        apply()
    }

    func fire(playlist: Playlist, startAt entryID: String? = nil, repeatOverride: Bool? = nil) {
        let replaced = audio.play(
            playlist: playlist, startAt: entryID, repeatOverride: repeatOverride)
        for cue in replaced { state.dismissAudio(cue) }
        state.fire(audio: CueAudio(playlistId: playlist.id))
        apply()
        appModel.markUsed(playlist.id)
    }

    func stopAudio(playlistID: String) {
        if let cue = audio.stop(playlistID: playlistID) { state.dismissAudio(cue) }
        apply()
    }

    func stopAudio(audioItemID: String) {
        if let cue = audio.stop(audioItemID: audioItemID) { state.dismissAudio(cue) }
        apply()
    }

    func fire(audioItem: AudioItem, repeatOverride: Bool? = nil) {
        let replaced = audio.play(audioItem: audioItem, repeatOverride: repeatOverride)
        for cue in replaced { state.dismissAudio(cue) }
        state.fire(audio: CueAudio(audioItemId: audioItem.id))
        apply()
        appModel.markUsed(audioItem.id)
    }

    private(set) var alertVisible = true

    /// The flash beat is shared by both alert slots, so one that holds
    /// steady stays up while the other one flashes.
    private var audienceAlertVisible: Bool {
        alertVisible || state.liveAlert?.behavior != .flash
    }
    private var flashClock: Timer?

    func fireAlert(
        id: String = UUID().uuidString,
        message: String, behavior: AlertBehavior,
        target: AlertTarget = .confidence, themeId: String? = nil,
        layer: LayerKind? = nil
    ) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        pendingAlertTheme?.cancel()
        pendingAlertTheme = nil

        let styling = target != .confidence ? themeId ?? "" : ""
        switch appModel.resident.themes.fireRead(styling) {
        case .now(let theme):
            show(alert: CueAlert(
                id: id, message: trimmed, behavior: behavior, target: target,
                theme: theme, layer: layer
            ))
        case .afterFill:
            pendingAlertTheme = Task { @MainActor [weak self] in
                await self?.appModel.themesFilled([styling])
                if let self, !Task.isCancelled {
                    self.pendingAlertTheme = nil
                    self.show(alert: CueAlert(
                        id: id, message: trimmed, behavior: behavior, target: target,
                        theme: self.appModel.theme(styling), layer: layer
                    ))
                }
            }
        }
    }

    private var pendingAlertTheme: Task<Void, Never>?

    private func show(alert: CueAlert) {
        var alert = alert
        // A message only for the stage clears itself (Settings › Show Setup ›
        // Stage messages); one the audience sees too stays until cleared. A
        // new message starts the time again.
        alert.firedAt = Date()
        alert.expiresAt = alert.target == .confidence
            ? StageMessageTiming.expiry(firedAt: alert.firedAt, duration: ShowSetup.shared.stageMessageDuration)
            : nil
        let theme = alert.theme
        state.fire(alert: alert, atHostTime: CACurrentMediaTime())
        alertVisible = true
        apply()
        scheduleAlertExpiry(for: alert)

        if let template = AlertSceneBuilder.alertsThemeSlide(in: theme) {
            for object in template.objects.map(SlideObjectNormalization.normalized) {
                if let mediaID = SlideSceneBuilder.fillMediaID(object),
                   !resolvedLoops(override: object.fill?.loops, mediaID: mediaID) {
                    restart(mediaID: mediaID)
                }
            }
        }
        syncFlashClock()
    }

    func fire(alertPreset: AlertPreset, message: String? = nil) {
        appModel.markUsed(alertPreset.id)
        fireAlert(
            id: alertPreset.id,
            message: message ?? alertPreset.message,
            behavior: alertPreset.behavior,
            target: alertPreset.target ?? .confidence,
            themeId: alertPreset.themeId,
            layer: alertPreset.layer.flatMap(LayerKind.init(rawValue:))
        )
    }

    func dismissAlert() {
        pendingAlertTheme?.cancel()
        pendingAlertTheme = nil
        alertExpiry?.cancel()
        alertExpiry = nil
        clear(function: .alerts)
    }

    /// Takes down one alert by id, whichever slot holds it, and leaves the
    /// other: tapping a live alert in the Alerts panel.
    func dismissAlert(id: String) {
        if state.liveStageAlert?.id == id {
            dismissStageMessage()
        } else if state.liveAlert?.id == id {
            pendingAlertTheme?.cancel()
            pendingAlertTheme = nil
            state.clearAudienceAlert(atHostTime: CACurrentMediaTime())
            apply()
            syncFlashClock()
        }
    }

    /// The stage panels' Clear: takes down the stage's own message and
    /// leaves an alert the room is reading. With no stage message, what the
    /// stage shows is an alert sent to both rooms, and that one goes.
    func dismissStageMessage() {
        guard state.liveStageAlert != nil else {
            dismissAlert()
            return
        }
        alertExpiry?.cancel()
        alertExpiry = nil
        state.clearStageAlert()
        apply()
        syncFlashClock()
    }

    private var alertExpiry: Task<Void, Never>?

    /// Takes a timed stage message down when its time is up. The stage
    /// screens already stop drawing it at that moment; this clears the
    /// controls, the readouts and the remote to match. It clears only the
    /// message it was set for: anything sent or cleared since wins.
    private func scheduleAlertExpiry(for alert: CueAlert) {
        // An alert without a time (one the audience sees) leaves a stage
        // message's countdown running: the two are on screen side by side.
        guard let expiresAt = alert.expiresAt else { return }
        alertExpiry?.cancel()
        alertExpiry = nil
        alertExpiry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0, expiresAt.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self,
                  let live = self.state.liveStageAlert,
                  live.id == alert.id, live.firedAt == alert.firedAt
            else { return }
            self.alertExpiry = nil
            // Not dismissAlert(): Clear's path also settles a slide that is
            // waiting to land, and running out of time mustn't drop one, nor
            // the alert the audience is reading.
            self.state.clearStageAlert()
            self.apply()
            self.syncFlashClock()
        }
    }

    private func syncFlashClock() {
        let needsClock = state.liveAlert?.behavior == .flash
            || state.liveStageAlert?.behavior == .flash
        if needsClock, flashClock == nil {
            let clock = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.alertVisible.toggle()
                    self.apply()
                }
            }
            RunLoop.main.add(clock, forMode: .common)
            flashClock = clock
        } else if !needsClock, let clock = flashClock {
            clock.invalidate()
            flashClock = nil
            if !alertVisible {
                alertVisible = true
                apply()
            }
        }
    }

    func clear(function: ShowFunction) {
        // A slide waiting to land (a look's exit, its theme loading) is
        // called off only by clearing slides; clearing alerts or media
        // would otherwise lose the operator's keypress.
        if function == .slides { settlePending() }
        if function == .media {
            stashExitTransition(for: Array(state.liveMedia.keys))
        }

        state.clear(function: function, atHostTime: CACurrentMediaTime())
        if function == .slides, state.liveSlide == nil {
            setLivePlace(nil, nil)
            cancelAutoAdvance()
            refreshNextSlide()
        }
        if function == .audio { audio.stop() }
        apply()
        if function == .alerts { syncFlashClock() }
    }

    private func stashExitTransition(for layers: some Sequence<LayerKind>) {
        for layer in layers {
            guard let cue = state.liveMedia[layer],
                  let item = appModel.media(cue.mediaId),
                  let own = RenderContext.sceneTransition(from: item.transition)
            else { continue }
            render.nextLiveTransitions[layer] = own
        }

    }

    func clear(layer: LayerKind) {
        if layer == .slide { settlePending() }
        stashExitTransition(for: [layer])
        state.clear(layer: layer, atHostTime: CACurrentMediaTime())
        if layer == .slide, state.liveSlide == nil {
            setLivePlace(nil, nil)
            cancelAutoAdvance()
            refreshNextSlide()
        }
        apply()
        if layer == .alerts { syncFlashClock() }
    }

    func clearAll(protecting: Set<LayerKind> = [], cancelsPendingActions: Bool = true) {
        settlePending()
        if cancelsPendingActions { actionRouter?.cancelPendingDelayedActions() }
        state.clearAll(includingAudio: true, protecting: protecting)
        audio.stop()
        endedPlanMediaItemID = nil

        if state.liveSlide == nil {
            setLivePlace(nil, nil)
            cancelAutoAdvance()
        }
        cancelMediaAdvance()
        refreshNextSlide()
        apply()
        syncFlashClock()
    }

    /// Clear All from its big button, the bar under the slides, the Clear
    /// popover and F1: everything on the audience screens and side TVs fades
    /// to black over a second, all sound fades out with it, and nothing is
    /// over the camera on the livestream until the next item goes up. Black
    /// goes off (the screens are black anyway). The stage keeps its layout.
    /// clearAll() itself (actions, the API) is unchanged.
    func clearEverything() {
        let fade = SceneTransition(kind: .dissolve, duration: Self.clearEverythingSeconds)
        for layer in LayerKind.allCases { render.nextLiveTransitions[layer] = fade }
        if state.isBlack { state.setBlack(false) }
        settlePending()
        actionRouter?.cancelPendingDelayedActions()
        state.clearAll(includingAudio: true, protecting: [])
        audio.stop(fade: Self.clearEverythingSeconds)
        endedPlanMediaItemID = nil
        if state.liveSlide == nil {
            setLivePlace(nil, nil)
            cancelAutoAdvance()
        }
        cancelMediaAdvance()
        refreshNextSlide()
        apply()
        syncFlashClock()
        ShowSetup.shared.streamMode = .off
        DiagnosticsStore.shared.note("show.clearEverything", detail: "faded to black, audio out, stream transparent")
    }

    static let clearEverythingSeconds: Double = 1.0

    /// Black is on: the audience screens and the livestream show solid black
    /// over what's live. See ShowState.isBlack for what ends it.
    var isBlack: Bool { state.isBlack }

    func setBlack(_ on: Bool) {
        guard state.isBlack != on else { return }
        state.setBlack(on)
        apply()
    }

    func toggleBlack() { setBlack(!state.isBlack) }

    func hasContent(function: ShowFunction) -> Bool {
        switch function {
        case .slides: state.liveSlide != nil
        case .media: !state.liveMedia.isEmpty
        case .overlays: !state.liveOverlays.isEmpty
        case .audio: !state.liveAudio.isEmpty
        case .alerts: state.hasAlert
        case .signage: false
        }
    }

    func hasContent(layer: LayerKind) -> Bool {
        switch layer {
        case .loopingVideos, .stillGraphics, .videos, .videoInput:

            state.liveMedia[layer] != nil
        case .slide:
            state.liveSlide != nil
        case .overlays:
            !state.liveOverlays.isEmpty
        case .alerts:
            state.hasAlert
        }
    }

    var hasAnyClearableContent: Bool {
        ShowFunction.allCases.contains { hasContent(function: $0) }
    }

    var liveSlideID: String? { state.liveSlide?.slide.id }

    var livePresentationID: String? { state.liveSlide?.presentation?.id }

    func isMediaLive(_ mediaID: String) -> Bool {
        state.liveMedia.values.contains { $0.mediaId == mediaID }
    }

    private(set) var nextSlideInfo: ConfidenceInfo.SlideText?

    /// The section of the slide the stage shows as next, for its group name
    /// and colour.
    private var nextSlideSection: PresentationSection?

    var nextSlideText: String? { nextSlideInfo?.body }

    /// The slide Next fires, blank or not: the phone remote draws it.
    struct NextSlideCue {
        let slide: Slide
        let presentation: Presentation?
    }

    private(set) var nextSlideCue: NextSlideCue?

    /// Where the next arrow key lands: the slide grid outlines that tile.
    struct SlidePlace: Equatable {
        let contextID: String
        let occurrence: Int
    }

    private(set) var nextPlace: SlidePlace?

    private(set) var slidePosition: ConfidenceInfo.SlidePosition?
    private(set) var currentItemName: String?
    private(set) var nextItemName: String?

    private struct FireContext {
        var upcoming: [(slide: Slide, presentation: Presentation?)] = []
        var slidePosition: ConfidenceInfo.SlidePosition?
        var currentItemName: String?
        var nextItemName: String?
        var nextPlace: SlidePlace?
    }

    static let nextSkipsBlanksKey = "confidence.nextSkipsBlankSlides"

    private var nextSkipsBlanks: Bool {
        UserDefaults.standard.object(forKey: Self.nextSkipsBlanksKey) as? Bool ?? true
    }

    func presentationEdited(_ id: String) {
        let onGlass = state.liveSlide?.presentation?.id == id || state.lastSlide?.presentation?.id == id
        let held = onGlass ? appModel.heldPresentation(id) : nil
        if held != nil || !onGlass {
            presentationEdited(id, fresh: held)
        } else {
            Task { [weak self] in
                if let self {
                    presentationEdited(id, fresh: await appModel.presentationsFilled([id])[id])
                }
            }
        }
    }

    /// A deck changed by something other than its grid (the website
    /// events sync), with the deck as written.
    func presentationReplaced(_ fresh: Presentation) {
        presentationEdited(fresh.id, fresh: fresh)
    }

    private func presentationEdited(_ id: String, fresh: Presentation?) {
        if let fresh {
            if state.liveSlide?.presentation?.id == id { followLiveOrder(in: fresh) }
            state.presentationEdited(fresh)
        }
        refreshNextSlide()

        // An edit that gives the live slide timing arms it. Timing already
        // counting, paused, waiting on the slide's builds, or a plan video's
        // move to the next item is left as it is.
        if autoAdvanceTimer == nil, autoAdvancePoll == nil,
           autoAdvancePending == nil, autoAdvanceAwaitingSteps == nil,
           autoAdvanceArmTimer == nil,
           mediaAdvanceTimer == nil, mediaAdvancePoll == nil,
           let live = state.liveSlide, live.presentation?.id == id,
           effectiveAdvance(
               slide: live.slide, presentation: live.presentation) != nil {
            armAutoAdvance(for: live.slide, in: live.presentation, keepingMediaAdvance: true)
        }
    }

    func presentationFillDidLand(_ id: String) {
        guard liveContextID != nil,
              let serviceID = appModel.currentServiceID,
              let service = try? appModel.service(serviceID),
              service.items.contains(where: { $0.refId == id })
        else { return }
        refreshNextSlide()
    }

    func refreshNextSlide() {
        let context = fireContext()
        nextSlideCue = context.upcoming.first.map { NextSlideCue(slide: $0.slide, presentation: $0.presentation) }
        let next = ConfidenceSceneBuilder.nextSlide(
            in: context.upcoming.map(\.slide), skippingBlanks: nextSkipsBlanks
        )
        let nextPresentation = next.flatMap { next in
            context.upcoming.first { $0.slide.id == next.id }?.presentation
        }
        nextSlideInfo = next.map { ConfidenceSceneBuilder.slideText(for: $0, in: nextPresentation) }
        // The next lines are another song's: they carry its name.
        if let nextPresentation, nextPresentation.presentationKind == .song,
           nextPresentation.id != state.liveSlide?.presentation?.id, !nextPresentation.name.isEmpty {
            nextSlideInfo?.heading = nextPresentation.name
        }
        nextSlideSection = next.flatMap { Self.section(of: $0, in: nextPresentation) }
        slidePosition = context.slidePosition
        currentItemName = context.currentItemName
        nextItemName = context.nextItemName
        if nextPlace != context.nextPlace { nextPlace = context.nextPlace }
        syncTileMarks()
        if state.hasLinkedText {

            apply()
        } else {
            pushConfidence()
        }
    }

    /// The plan's slides in walk order, kept while neither the plan nor any
    /// deck has changed (PlanSlideIndex). Every fire used to arrange every
    /// deck in the plan again on the main thread and search the result.
    private struct PlanIndexKey: Equatable {
        let service: Service
        let deckEpoch: Int
        let deckFills: Int
    }

    @ObservationIgnored private var planIndexCache: (key: PlanIndexKey, index: PlanSlideIndex)?

    private func planSlideIndex(for service: Service) -> PlanSlideIndex {
        // Untracked reads: this runs inside fires and onChange handlers, and
        // must not make a view depend on every deck edit.
        let key = PlanIndexKey(
            service: service,
            deckEpoch: appModel.kindVersions.untracked(.presentation),
            deckFills: appModel.tableFills.untracked(.presentation))
        if let cached = planIndexCache, cached.key == key { return cached.index }
        var items: [PlanSlideIndex.Item] = []
        var missing = false
        for item in appModel.runOfShow(service) where item.itemKind == .presentation {
            guard let presentation = appModel.presentation(item.refId) else {
                missing = true
                continue
            }
            items.append(PlanSlideIndex.Item(
                itemID: item.id, arrangementId: item.arrangementId, presentation: presentation))
        }
        let index = PlanSlideIndex(items: items)
        // A deck still filling isn't in it yet; its fill lands as a new
        // fills version and the next look builds it again. Nothing missing
        // is never kept, so a deck that is gone can't stay out by accident.
        planIndexCache = missing ? nil : (key, index)
        return index
    }

    private func fireContext() -> FireContext {
        var context = FireContext()
        guard let contextID = liveContextID, let occurrence = liveOccurrence else { return context }

        if let serviceID = appModel.currentServiceID,
           let service = try? appModel.service(serviceID),
           let itemIndex = service.items.firstIndex(where: { $0.id == contextID }) {
            let index = planSlideIndex(for: service)
            let positions = index.entries
            guard let current = index.position(itemID: contextID, occurrence: occurrence) else { return context }
            context.upcoming = positions[(current + 1)...].map { ($0.slide, $0.presentation) }
            if positions.indices.contains(current + 1) {
                let next = positions[current + 1]
                context.nextPlace = SlidePlace(contextID: next.itemID, occurrence: next.occurrence)
            }
            context.slidePosition = ConfidenceInfo.SlidePosition(
                index: occurrence + 1,
                total: index.count(itemID: contextID)
            )
            context.currentItemName = service.items[itemIndex].name

            let show = appModel.runOfShow(service)
            if let showIndex = show.firstIndex(where: { $0.id == contextID }) {
                context.nextItemName = show[(showIndex + 1)...]
                    .first { $0.itemKind != .header }?.name
            }
            return context
        }

        guard let (presentation, arrangementId) = liveDeck else { return context }
        let slides = SlideSceneBuilder.arrangedSlides(for: presentation, arrangementId: arrangementId)
        if slides.indices.contains(occurrence) {
            context.slidePosition = ConfidenceInfo.SlidePosition(
                index: occurrence + 1, total: slides.count
            )
        }
        if slides.indices.contains(occurrence + 1) {
            context.upcoming = slides[(occurrence + 1)...].map { ($0, presentation) }
            context.nextPlace = SlidePlace(contextID: contextID, occurrence: occurrence + 1)
        }
        return context
    }

    /// The picture filling the main screen, for the window's backdrop.
    private var livePictureID: String? {
        for layer in [LayerKind.videos, .stillGraphics, .loopingVideos] {
            if let id = state.liveMedia[layer]?.mediaId, appModel.media(id) != nil { return id }
        }
        if let id = state.liveSlide?.slide.background?.mediaId, !id.isEmpty, appModel.media(id) != nil { return id }
        return nil
    }

    // MARK: Browser slides

    /// The live Browser slide's window, while its slide is up.
    private(set) var browserCapture: BrowserCapture?
    @ObservationIgnored private var browserSyncQueued = false

    /// After each change on air, a Browser slide going up opens and records
    /// its window, and one coming down stops it. Run after apply() returns.
    private func queueBrowserSync() {
        guard !browserSyncQueued else { return }
        browserSyncQueued = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.browserSyncQueued = false
                self?.syncBrowser()
            }
        }
    }

    /// The live Browser or Sidekick slide's zoom, while one is up.
    var browserZoom: Double? { browserCapture.map { BrowserSlides.zoom($0.source) } }

    func canZoomBrowser(by step: Int) -> Bool {
        guard let capture = browserCapture else { return false }
        return BrowserSlides.steppedZoom(capture.source, by: step) != nil
    }

    /// Zooms the live Browser slide in (+1), out (−1) or back to 100% (0),
    /// live, and keeps the zoom on the slide for next time.
    func zoomBrowser(by step: Int) {
        guard let capture = browserCapture,
              let zoom = BrowserSlides.steppedZoom(capture.source, by: step)
        else { return }
        capture.setZoom(zoom)
        let stored: Double? = abs(zoom - 1) < 0.001 ? nil : zoom
        if let live = state.liveSlide, live.slide.id == capture.slideID, let presentationID = live.presentation?.id {
            _ = appModel.updateSlide(presentationID: presentationID, slideID: capture.slideID, undoLabel: "Zoom") { slide in
                slide.browser?.zoom = stored
            }
        }
        DiagnosticsStore.shared.note("browser.slide", detail: "zoom \(Int((zoom * 100).rounded()))%")
    }

    private func syncBrowser() {
        let slide = state.liveSlide?.slide
        let wanted = slide.flatMap { slide in
            slide.browser.flatMap { BrowserSlides.isReady($0) ? (slide.id, $0) : nil }
        }
        // Zoom alone changes the window in place (the live capture holds it
        // while the slide is up), never opening it again.
        if let current = browserCapture, let wanted, current.slideID == wanted.0,
           BrowserSlides.sameExceptZoom(current.source, wanted.1) { return }
        if let old = browserCapture {
            old.stop()
            browserCapture = nil
            if state.liveMedia[.videos]?.mediaId == old.engineID {
                state.clear(layer: .videos, atHostTime: CACurrentMediaTime())
                apply()
            }
        }
        guard let (slideID, source) = wanted else { return }
        let capture = BrowserCapture(slideID: slideID, source: source)
        capture.onAudio = mixer.outsideMediaLevelSink
        browserCapture = capture
        let frames = capture.frames
        render.media.registerLiveSource(id: capture.engineID, latestFrame: { frames.value }, onStop: {})
        // Over the slide's background, under its words (a Browser slide has
        // none, and no theme, so nothing covers the page).
        state.fire(media: CueMedia(mediaId: capture.engineID), on: .videos)
        apply()
        Task { await capture.start() }
    }

    private func apply() {
        defer {
            AmbientPalette.shared.follow(
                scene: render.liveScene, pictureID: livePictureID, model: appModel, render: render)
            queueBrowserSync()
        }

        let pageTurn = Paging.Turn.following(
            UserDefaults.standard.string(forKey: "transition.slide.kind").flatMap(TransitionKind.init(rawValue:)),
            duration: UserDefaults.standard.object(forKey: "transition.slide.duration") as? Double ?? SlideTransitionDefault.duration)

        if state.pageTurn != pageTurn {
            state.pageTurn = pageTurn
        }

        // Every fire and Clear All can end Black, so it's read back here
        // rather than at each of them.
        let endsBlack = render.outputs.isBlack && !state.isBlack
        if endsBlack {
            // What was blacked out mustn't come back on its way out: the
            // engines still hold it, and a dissolve to what was just fired
            // would show it for the length of the transition. The room cuts
            // from black to the new picture instead, and the cover comes off
            // only once the engines hold it, below.
            for layer in LayerKind.allCases {
                render.nextLiveTransitions[layer] = .cut
            }
        } else {
            render.outputs.setBlack(state.isBlack)
        }

        pushConfidence()
        let now = Date()
        let base = state.scene(
            alertVisible: audienceAlertVisible,
            linkedText: render.confidenceInfo, at: now
        )

        .applyingMediaEffects { appModel.mediaSceneEffects(id: $0) }
        .framingMedia { appModel.mediaPixelSize(id: $0) }

        var variants: [String: RenderScene] = [:]
        for (themeID, theme) in slideThemeOverrides {
            variants[themeID] = state.scene(
                alertVisible: audienceAlertVisible,
                linkedText: render.confidenceInfo,
                slideThemeOverride: theme, at: now
            )
            .applyingMediaEffects { appModel.mediaSceneEffects(id: $0) }
            .framingMedia { appModel.mediaPixelSize(id: $0) }
        }
        func pixelSize(_ mediaID: String) -> CGSize? {
            appModel.media(mediaID).flatMap { item -> CGSize? in
                guard let width = item.pixelWidth, let height = item.pixelHeight else { return nil }
                return CGSize(width: width, height: height)
            }
        }
        // The picture stands in for the slide, so it leaves with it: a
        // cleared slide clears the picture too.
        for (key, mediaID) in slideImageOverrides where state.liveSlide != nil {
            variants[key] = StreamLowerThirdImage.scene(replacingSlideOf: base, mediaID: mediaID, imageSize: pixelSize(mediaID))
        }
        // The side TVs carry the live slide's own picture for them when it
        // has one (a sermon slide's "_SideTVs"), else the room's scene with
        // a song's lyrics larger, made from the same base each time so they
        // never drift from it.
        let setup = ShowSetup.shared
        sideTVsPictureID = setup.sideTVsOn
            ? SideTVsPicture.mediaID(of: state.liveSlide?.slide) { appModel.media($0) != nil } : nil
        if let picture = sideTVsPictureID {
            variants[SideScreenLyrics.variantKey] = SideTVsPicture.scene(
                replacingSlideOf: base, mediaID: picture, imageSize: pixelSize(picture))
        } else if setup.sideTVsOn, let sideDesign = sideTVsDesign() {
            // A sermon slide on a series theme: the theme's side TVs version
            // of its design (the same words larger and centered on the same
            // background), as the livestream draws its lower third.
            variants[SideScreenLyrics.variantKey] = state.scene(
                alertVisible: audienceAlertVisible, linkedText: render.confidenceInfo,
                slideThemeOverride: sideDesign, at: now)
                .applyingMediaEffects { appModel.mediaSceneEffects(id: $0) }
                .framingMedia { appModel.mediaPixelSize(id: $0) }
        } else if setup.sideTVsOn {
            variants[SideScreenLyrics.variantKey] = SideScreenLyrics.scene(
                base, presentation: state.liveSlide?.presentation, scale: setup.sideTVsLyricScale,
                dim: setup.sideTVsDim)
        }
        render.setLiveScenes(
            base, variants: variants,
            streamKey: StreamRouter.variantKey, streamDissolve: setup.streamLowerThirdDissolve)
        if endsBlack { render.outputs.setBlack(false) }
        syncScreenVideo()
        syncMedia()
        syncLinkedTextClock()
        syncExitSweep()

        appModel.noteOnAirDeck(livePresentationID)
        syncTileMarks()
    }

    private var slideThemeOverrides: [String: Theme] = [:]

    /// A slide's lower-third picture for the livestream, by routing key.
    private var slideImageOverrides: [String: String] = [:]

    /// The live slide's side TVs picture while the side TVs show it.
    private var sideTVsPictureID: String?

    /// The live slide's theme cut down to its design's side TVs version,
    /// when the theme has one (series themes do; SermonSideTVs).
    private func sideTVsDesign() -> Theme? {
        guard let live = state.liveSlide, let theme = live.theme,
              let design = SlideSceneBuilder.themeSlide(for: live.slide, theme: theme)
        else { return nil }
        return SermonSideTVs.scoped(theme, category: design.name)
    }

    func setSlideThemeOverrides(_ overrides: [String: Theme], images: [String: String] = [:]) {
        guard overrides != slideThemeOverrides || images != slideImageOverrides else { return }
        slideThemeOverrides = overrides
        slideImageOverrides = images

        state.slideThemeOverrides = overrides.sorted { $0.key < $1.key }.map(\.value)
        apply()
    }

    private var linkedTextClock: Timer?

    private func syncLinkedTextClock() {

        let alertTicks = [state.liveAlert, state.liveStageAlert].contains {
            $0.map { LinkedText.alertMessageHasTimerToken($0.message, timers: render.confidenceInfo.timers) } ?? false
        }
        let interval = state.linkedTextTickInterval(
            slideThemeOverrides: Array(slideThemeOverrides.values)
        ) ?? (alertTicks ? 1.0 : nil)
        if let interval {

            if linkedTextClock?.timeInterval != interval {
                linkedTextClock?.invalidate()
                let clock = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.apply()
                    }
                }
                RunLoop.main.add(clock, forMode: .common)
                linkedTextClock = clock
            }
        } else if let clock = linkedTextClock {
            clock.invalidate()
            linkedTextClock = nil
        }
    }

    private func pushConfidence() {
        var info = render.confidenceInfo
        info.current = state.liveSlide.map {
            var text = ConfidenceSceneBuilder.slideText(for: $0.slide, in: $0.presentation)

            if let step = state.slideAnimationStep {
                text.stepIndex = step.consumed
                text.stepCount = step.total
            }
            return text
        }
        info.next = nextSlideInfo

        info.nextStep = state.liveSlide.flatMap { _ -> ConfidenceInfo.SlideText? in
            guard let step = state.slideAnimationStep, step.consumed < step.total else { return nil }

            return state.upcomingRevealText().map { ConfidenceInfo.SlideText(body: $0) }
        }

        info.last = state.lastSlide.map {
            ConfidenceSceneBuilder.slideText(for: $0.slide, in: $0.presentation)
        }
        info.slidePosition = slidePosition
        info.currentItemName = currentItemName

        let currentSection = state.liveSlide.flatMap { Self.section(of: $0.slide, in: $0.presentation) }
        let palette = appModel.groupColors
        info.currentGroupName = currentSection?.name
        info.currentGroupColorHex = currentSection?.resolvedColorHex(paletteColors: palette)
        info.nextGroupName = nextSlideSection?.name
        info.nextGroupColorHex = nextSlideSection?.resolvedColorHex(paletteColors: palette)
        info.nextItemName = nextItemName

        info.currentPresentationName = state.liveSlide?.presentation?.name
        info.alert = state.stageAlert
        info.alertVisible = alertVisible || state.stageAlert?.behavior != .flash
        render.confidenceInfo = info
    }

    private static func section(of slide: Slide, in presentation: Presentation?) -> PresentationSection? {
        guard let sectionId = slide.sectionId, !sectionId.isEmpty else { return nil }
        return presentation?.sections?.first { $0.id == sectionId }
    }

    private var confidenceMediaWants: [String: Bool?] = [:]

    func setConfidenceMediaWants(_ wants: [String: Bool?]) {
        guard wants != confidenceMediaWants else { return }
        confidenceMediaWants = wants

        syncMedia()
    }

    private var previewMediaWants: [String: Bool?] = [:]

    func setPreviewMediaWants(_ wants: [String: Bool?]) {
        if wants != previewMediaWants {
            previewMediaWants = wants
            syncMedia()
        }
    }

    private func syncMedia() {
        let onAir = state.wantedMedia(
            slideThemeOverrides: Array(slideThemeOverrides.values)
        )
        .merging(confidenceMediaWants) { show, _ in show }
        .merging(slideImageOverrides.values.map { ($0, Bool?.none) }) { show, _ in show }
        .merging([sideTVsPictureID].compactMap { $0 }.map { ($0, Bool?.none) }) { show, _ in show }
        let wanted = MonitoringMedia.wanted(onAir: onAir, monitoring: previewMediaWants)
        let wantedIDs = Set(wanted.keys)

        let heldFor = render.transitions.heldMedia()
            .merging(render.heldVariantMedia()) { max($0, $1) }
        let held = Set(heldFor.keys).intersection(liveMediaIDs)
        for id in liveMediaIDs.subtracting(wantedIDs) {

            if id.hasPrefix("input::"), VideoInputInventory.shared.isInventoried(engineID: id) {
                continue
            }
            if held.contains(id) { continue }
            render.media.stop(id: id)
        }
        // A video still on screen only while it dissolves away takes its
        // sound down over the same time, rather than cutting off when the
        // dissolve ends.
        render.media.setAudioFades(heldFor.filter { held.contains($0.key) && !wantedIDs.contains($0.key) })
        let added = wantedIDs.subtracting(liveMediaIDs)
        liveMediaIDs = wantedIDs.union(held)
        if !held.isEmpty, !transitionResweepScheduled {
            transitionResweepScheduled = true
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                self?.transitionResweepScheduled = false
                self?.syncMedia()
            }
        }

        let liveNamedInputs = MonitoringMedia.liveInputs(
            onAir: onAir, prefix: VideoInputInventory.engineIDPrefix)
        mixer.setLiveVideoInputs(liveNamedInputs)

        pushLiveInputVisibility(liveNamedInputs)
        let seeds = state.transportSeeds()
        media.refresh(seeds: seeds)
        guard !added.isEmpty, let blobs else { return }
        // Videos start from here, not from a task on the main actor: such a
        // task waits for the main thread to come free before it even opens
        // the file, and again before it plays, so on a busy Present page a
        // song's background came up a third of a second or more after its
        // words. The engine is safe to drive from any thread; only the
        // bookkeeping comes back to the main actor.
        let videos = added.compactMap { mediaID -> StartingVideo? in
            guard !mediaID.hasPrefix(ScreenMirrorService.prefix), !mediaID.hasPrefix("input::"),
                  let item = appModel.media(mediaID), item.mediaKind == .video,
                  let url = blobs.url(forHash: item.fileHash)
            else { return nil }
            return StartingVideo(
                mediaID: mediaID, name: item.name, url: url,
                loop: (wanted[mediaID] ?? nil) ?? item.playsLooping,
                options: PlaybackOptions(inPoint: item.inPoint, outPoint: item.outPoint, rate: item.playRate, gainDB: item.levelGainDB))
        }
        if !videos.isEmpty { startVideos(videos, seeds: seeds) }
        let starting = Set(videos.map(\.mediaID))
        let rest = added.filter { !starting.contains($0) }
        guard !rest.isEmpty else { return }
        // Media cleared or replaced while it loads is left unstarted: the
        // clear already ran, and nothing would stop it later.
        Task { [weak self, render, appModel, media] in
            for mediaID in rest {

                if mediaID.hasPrefix(ScreenMirrorService.prefix) {
                    ScreenMirrorService.shared.start(id: mediaID, render: render)
                    continue
                }

                if mediaID.hasPrefix("input::") {
                    if mediaID.hasPrefix(VideoInputInventory.engineIDPrefix) {

                        VideoInputInventory.shared.startIfNeeded(engineID: mediaID)
                    } else {

                        Self.startLiveInput(id: mediaID, render: render)
                    }
                    continue
                }
                guard let item = appModel.media(mediaID)
                else { continue }
                guard let url = blobs.url(forHash: item.fileHash) else {

                    DiagnosticsStore.shared.note("media.file.missing", detail: item.name)
                    continue
                }
                switch item.mediaKind {
                case .video:
                    let prepared: PreparedMedia
                    do {
                        prepared = try await render.media.prepare(url: url)
                    } catch {
                        self?.videoCouldNotPlay(
                            mediaID: mediaID, name: item.name, reason: MediaEngine.describe(error))
                        continue
                    }
                    guard self?.isLiveMedia(mediaID) == true else { continue }
                    render.media.play(
                        prepared, id: mediaID,
                        loop: (wanted[mediaID] ?? nil) ?? item.playsLooping,

                        options: PlaybackOptions(
                            inPoint: item.inPoint, outPoint: item.outPoint,
                            rate: item.playRate, gainDB: item.levelGainDB
                        )
                    )
                    DiagnosticsStore.shared.note("media.play.start", detail: "\(item.name) — \(prepared.summary)")
                    self?.watchFirstPicture(mediaID: mediaID, name: item.name)
                case .image:
                    guard await self?.isLiveMedia(mediaID) == true else { continue }
                    do {
                        _ = try await render.media.showStill(url: url, id: mediaID)
                    } catch {
                        DiagnosticsStore.shared.note(
                            "media.still.failed", detail: "\(item.name) — \(MediaEngine.describe(error))")
                    }
                }
            }

            media.refresh(seeds: seeds)
        }
    }

    private func isLiveMedia(_ id: String) -> Bool { liveMediaIDs.contains(id) }

    /// A video the screens want, with everything needed to start it.
    private struct StartingVideo: Sendable {
        let mediaID: String
        let name: String
        let url: URL
        let loop: Bool
        let options: PlaybackOptions
    }

    /// Opens and plays videos off the main thread, in order. One taken off
    /// the screens while it opened is left unstarted, as before; a player
    /// standing by for it (PlanPreloader) is taken by `play`.
    private func startVideos(_ videos: [StartingVideo], seeds: [TransportSeed]) {
        let engine = render.media
        let live = liveMediaBox
        Task.detached(priority: .userInitiated) { [weak self] in
            for video in videos {
                let prepared: PreparedMedia
                do {
                    prepared = try await engine.prepare(url: video.url)
                } catch {
                    await self?.videoCouldNotPlay(
                        mediaID: video.mediaID, name: video.name, reason: MediaEngine.describe(error))
                    continue
                }
                guard live.value.contains(video.mediaID) else { continue }
                let summary = prepared.summary
                engine.play(prepared, id: video.mediaID, loop: video.loop, options: video.options)
                // Taken off the screens in the moment between the check and
                // the play: the main thread's stop already ran, so this one
                // stops it rather than leave a player no one will stop. The
                // check and the stop hold the live set's lock together: were
                // the id put straight back on between them, the stop would
                // land on the player its new start had just made, and the
                // screens would end up with none. Put back on, the main
                // thread waits here and its new start comes after the stop.
                let stillLive = live.withLock { ids -> Bool in
                    guard ids.contains(video.mediaID) else {
                        engine.stop(id: video.mediaID)
                        return false
                    }
                    return true
                }
                guard stillLive else { continue }
                await MainActor.run {
                    DiagnosticsStore.shared.note("media.play.start", detail: "\(video.name) — \(summary)")
                    self?.watchFirstPicture(mediaID: video.mediaID, name: video.name)
                    self?.media.refresh(seeds: seeds)
                }
            }
        }
    }

    // MARK: A video that can't play

    /// The last video that couldn't play, for the banner over the show.
    struct MediaProblem: Identifiable, Equatable {
        let id = UUID()
        let mediaID: String
        let name: String
        /// Its file isn't on this Mac (not synced yet), rather than a
        /// file AVFoundation refused.
        var fileMissing = false
    }

    private(set) var mediaProblem: MediaProblem?

    func dismissMediaProblem() { mediaProblem = nil }

    /// Media whose file isn't on this Mac was asked for. Nothing goes on
    /// the screens, so without the banner the operator would see nothing
    /// happen and not know why.
    private func mediaFileMissing(_ item: MediaItem) {
        DiagnosticsStore.shared.note("media.fire.missingFile", detail: item.name)
        mediaProblem = MediaProblem(mediaID: item.id, name: item.name, fileMissing: true)
    }

    /// The engine heard from AVFoundation about one of its videos.
    private func videoReported(_ problem: PlaybackProblem, mediaID: String) {
        let name = appModel.media(mediaID)?.name ?? mediaID
        switch problem {
        case .failed(let reason):
            videoCouldNotPlay(mediaID: mediaID, name: name, reason: reason)
        case .stalled:
            let state = render.media.playbackDiagnostics(id: mediaID) ?? "no player"
            DiagnosticsStore.shared.note("media.play.stalled", detail: "\(name) — \(state)")
        }
    }

    /// A video that won't play comes off the screens rather than holding
    /// them: left up, its layer waits for frames that never come, its plan
    /// item stays live, and a countdown never moves the plan on. The
    /// operator is told, and the reason goes to Diagnostics. The engine
    /// has already let go of a player that failed; one that never opened
    /// had none.
    private func videoCouldNotPlay(mediaID: String, name: String, reason: String) {
        DiagnosticsStore.shared.note("media.play.failed", detail: "\(name) — \(reason)")
        guard isLiveMedia(mediaID) else { return }
        let layers = state.liveMedia.filter { $0.value.mediaId == mediaID }.map(\.key)
        for layer in layers { clear(layer: layer) }
        mediaProblem = MediaProblem(mediaID: mediaID, name: name)
    }

    /// A video that has shown nothing a few seconds after it started is
    /// written to Diagnostics with the player's state: the decoder falling
    /// behind on a big file looks like this, and no error ever comes.
    private func watchFirstPicture(mediaID: String, name: String) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, self.isLiveMedia(mediaID),
                  !self.render.media.hasPicture(id: mediaID),
                  let state = self.render.media.playbackDiagnostics(id: mediaID)
            else { return }
            DiagnosticsStore.shared.note("media.play.noPicture", detail: "\(name) — \(state)")
        }
    }

    private static func startLiveInput(id: String, render: RenderContext) {
        let parts = id.split(separator: ":", omittingEmptySubsequences: true)
        guard parts.count >= 3, parts[0] == "input" else { return }
        let source = parts.dropFirst(2).joined(separator: ":")
        switch parts[1] {
        case "item":

            VideoInputInventory.shared.startIfNeeded(engineID: id)
        case "camera":

            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { granted in
                    Task { @MainActor in
                        if granted {
                            startLiveInput(id: id, render: render)
                        } else {
                            DiagnosticsStore.shared.note(
                                "input.camera", detail: "permission declined")
                        }
                    }
                }
                return
            case .denied, .restricted:
                DiagnosticsStore.shared.note(
                    "input.camera",
                    detail: "permission denied — enable in System Settings › Privacy › Camera")
                return
            default:
                break
            }
            guard let device = AVCaptureDevice(uniqueID: source) else {
                DiagnosticsStore.shared.note("input.camera", detail: "device missing: \(source)")
                return
            }
            do {
                try render.media.startCapture(device: device, id: id)
                DiagnosticsStore.shared.note(
                    "input.camera", detail: "started: \(device.localizedName)")
            } catch {
                DiagnosticsStore.shared.note("input.camera", detail: "start failed: \(error)")
            }
        case "ndi":
            do {
                let library = try NDILibrary.load()
                let input = NDIInputSource(library: library, sourceNameContaining: source)
                render.media.registerLiveSource(
                    id: id,
                    latestFrame: { input.latestFrame() },
                    onStop: { input.stop() })
            } catch {
                DiagnosticsStore.shared.note("input.ndi", detail: "runtime unavailable: \(error)")
            }
        default:
            break
        }
    }
}
