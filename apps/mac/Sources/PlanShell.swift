import PresenterCore
import RenderEngine
import SwiftUI
import UniformTypeIdentifiers

/// The main window: the plans (or the library) above the chosen plan's
/// items, the slides, and every screen's preview. In Present and Schedule
/// the plan and the screens are panels that fold away to give the slides
/// the room (see ShellPanel): the plan to a bubble at the top left, the
/// screens to a strip of tiny previews at the top right, each opening on
/// hover and docking beside the slides on a click. Clear All, the sermon
/// time and the microphone sit in a bar over the slides either way. Edit
/// keeps the split view's own sidebar.
struct PlanShell: View {
    @Bindable var model: AppModel
    let render: RenderContext?
    let controls: ServiceControls?
    let layout: PresentLayoutController?

    @HotDefault("appMode") private var modeRaw = AppMode.present.rawValue
    @HotDefault(MediaDrawer.openKey) private var mediaBinOpen = false
    @HotDefault(ShellPanel.Side.plans.defaultsKey) private var planPinnedStored = ShellPanel.Side.plans.pinnedByDefault
    @HotDefault(ShellPanel.Side.screens.defaultsKey) private var screensPinnedStored = ShellPanel.Side.screens.pinnedByDefault
    /// The panels' states. The window reads only whether each is pinned;
    /// the pointer coming and going redraws the panel alone.
    @State private var planBox = ShellPanelBox(.plans)
    @State private var screensBox = ShellPanelBox(.screens)
    /// The screens hidden from the column (its eye menu); the strip leaves them out too.
    @HotDefault("monitors.hidden") private var hiddenScreens = ""
    @HotDefault("shell.topPane") private var topPane = TopPane.plans
    /// View › Show Whole Plan: Present shows every item's slides on one
    /// scrolling page, in order; off, just the selected item's.
    @HotDefault(Self.wholePlanKey) private var showWholePlan = true
    /// The selected plan item, in an object of its own. As `@State` here
    /// every pick re-ran this view, and with it the top bar, both panels
    /// and every button and menu in the window (36 buttons and 13 menus a
    /// click in Instruments), before the page had moved. The views that
    /// show the selection read it; this one only sets it.
    @State private var selection = PlanPageFocus()

    private var itemID: String? {
        get { selection.itemID }
        nonmutating set { if selection.itemID != newValue { selection.itemID = newValue } }
    }

    /// The plan panel's width, as the operator last dragged it.
    @HotDefault(ShellMetrics.planWidthKey) private var planWidthSetting: Double = ShellMetrics.planWidth

    private var planWidth: CGFloat {
        min(max(planWidthSetting, ShellMetrics.planWidthRange.lowerBound), ShellMetrics.planWidthRange.upperBound)
    }
    /// The slides area's height, which the media bin stays inside.
    @State private var slidesAreaHeight: CGFloat?
    /// Whether the page has already scrolled to the selected item, so a
    /// selection that came from the page itself doesn't jump it.
    @State private var focusScrollBox = PresentFocusScrollBox()

    private var presentFocusScroll: PresentFocusScroll {
        get { focusScrollBox.core }
        nonmutating set { focusScrollBox.set(newValue) }
    }
    /// The bottom bar's room, measured: what fits beside the control bar.
    @State private var bottomBarWidth: CGFloat = 0
    /// In full screen the window has no title bar for the top bar to sit in,
    /// so the columns make room for it themselves.
    @State private var isFullScreen = false
    /// The split view's own sidebar is Edit's; Present and Schedule start
    /// with it folded, so it doesn't flash open on launch.
    @State private var columns: NavigationSplitViewVisibility =
        UserDefaults.standard.string(forKey: "appMode") == AppMode.edit.rawValue ? .all : .detailOnly
    @State private var creatingPlan = false
    @State private var controlsShown = false
    @State private var addingVideo = false
    /// Songs open in the slide editor like everything else; Words & Chords
    /// switches to the card-by-card song editor.
    @State private var songWordsEditor = false
    /// The stage layout open from a slide's Stage switch.
    @State private var stageEdit: StageEdit?
    @State private var messagePlanID: String?
    @State private var themeFromImage = false
    @State private var scriptureShown = false
    /// The plan whose message notes are being imported.
    @State private var notesPlanID: String?
    @State private var schedulePlanID: String?
    /// The plan being saved as a template, while its message length is asked.
    @State private var templatePlanID: String?
    /// Past plans fold away under their header; closed unless opened.
    @HotDefault("plans.pastExpanded") private var pastExpanded = false
    @State private var simpleModePIN: PinFlow?
    @State private var confirmingSimpleMode = false
    /// Where the Add to Plan popover is open from, if it is.
    @State private var addAnchor: AddAnchor?
    @State private var newSongShown = false
    @State private var libraryPick: LibraryPick?
    /// The top bar's slide builders (Songs, Points, and Sermon when no plan
    /// is open; with one, Sermon is the plan's message notes).
    @State private var songSearchShown = false
    @State private var pointsShown = false
    @State private var serviceDayShown = false
    @State private var sermonLibraryShown = false
    /// The top bar's search, and the space its button grows into the field in.
    @State private var search = TopBarSearch()
    @Namespace private var searchSpace
    /// The window's width, measured, which decides what the top bar shows;
    /// and the title bar's height, which the bar matches.
    @State private var barWidth: CGFloat = 1480
    /// Where the Media button goes back to.
    @State private var modeBeforeMedia = AppMode.present.rawValue
    /// The slide editor, when one is open: built slides go into it.
    @FocusedValue(\.slideEditor) private var slideEditor
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Shared with Settings › Present and the View menu.
    static let wholePlanKey = "present.continuous"

    enum TopPane: String { case plans, library }

    @Environment(\.confidenceMonitor) private var confidenceMonitor

    private var workspaceImportAction: MenuAction? {
        guard let render, let controls else { return nil }
        return MenuAction("workspaceImport") {
            WorkspaceImportRunner(
                model: model, render: render, controls: controls,
                confidenceMonitor: confidenceMonitor
            ).present()
        }
    }

    /// Find (⌘F) opens the top bar's search, the same as its Search button,
    /// and closes it again when it's open.
    private var findInLibraryAction: MenuAction? {
        runOnly ? nil : MenuAction("findInLibrary") { toggleSearch() }
    }

    private static let presentNewSlideAction = MenuAction("presentNewSlide") {
        NewSlideRouter.shared.request()
    }

    private var mode: AppMode { AppMode(rawValue: modeRaw) ?? .present }
    private var runOnly: Bool { layout?.runOnly ?? false }

    var body: some View {
        let _ = BodyMeter.tick(.planShell)
        withSheets
            .animation(HopeMotion.ui(reduced: reduceMotion), value: model.currentServiceID)
            .onChange(of: model.currentServiceID) { _, _ in
                itemID = nil
                presentFocusScroll.reset()
                ensurePlanOpeners()
            }
            // Coming back to Present (or to the whole plan) lands on the
            // selected item again.
            .onChange(of: modeRaw) { _, _ in presentFocusScroll.reset() }
            .onChange(of: showWholePlan) { _, _ in presentFocusScroll.reset() }
            .onChange(of: planOpenersKey) { ensurePlanOpeners() }
            // Whatever is opened next opens on its slide (Audience): Stage
            // and Words & Chords belong to the item they were chosen on, and
            // don't follow into another item, another trip into Edit, or a
            // slide's Edit….
            .background(PlanPageFocusFollow(focus: selection) { _ in
                resetEditorFace()
                syncSidebar()
            })
            .onChange(of: model.selectedEntryID) { _, _ in resetEditorFace() }
            // A theme or stage layout opened from a menu (Theme Editor) isn't
            // a plan item: let go of the item, or the editor keeps showing
            // the item's slides instead. Counted, so opening the same theme
            // again still works.
            .onChange(of: model.editorOpenCount) { _, _ in
                if let id = model.selectedEntryID, let kind = model.indexEntry(id)?.kind,
                   kind == .theme || kind == .confidenceLayout {
                    itemID = nil
                }
            }
            .onChange(of: modeRaw) { _, _ in resetEditorFace() }
            .onChange(of: model.pendingEditorSlideID) { _, slideID in
                if slideID != nil, stageEdit != nil || songWordsEditor {
                    stageEdit = nil
                    songWordsEditor = false
                }
            }
            .task { await appeared() }
            // Missing media in the plan just opened, said first thing.
            .modifier(PlanMissingMediaPrompt(model: model))
    }

    /// The workspace with its sheets; split from `body` so each half
    /// type-checks in reasonable time.
    private var withSheets: some View {
        face
            .modifier(AnthemSessionImportPresenter(model: model))
            .sheet(item: Binding(get: { messagePlanID.map(IdentifiedID.init) }, set: { messagePlanID = $0?.id })) { plan in
                PlanMessageSheet(model: model, planID: plan.id)
            }
            .sheet(item: Binding(get: { notesPlanID.map(IdentifiedID.init) }, set: { notesPlanID = $0?.id })) { plan in
                SermonImportSheet(model: model, planID: plan.id)
            }
            .sheet(item: Binding(get: { templatePlanID.map(IdentifiedID.init) }, set: { templatePlanID = $0?.id })) { item in
                if let plan = model.resident.services.value(item.id) {
                    SermonLengthPrompt(initialMinutes: TemplateSermonLength.suggestedMinutes(for: plan, model: model)) { minutes in
                        saveTemplate(from: plan, sermonSeconds: SermonTimer.seconds(minutes: minutes))
                    }
                }
            }
            .sheet(item: Binding(get: { schedulePlanID.map(IdentifiedID.init) }, set: { schedulePlanID = $0?.id })) { plan in
                ScheduleServiceSheet(model: model, planID: plan.id)
            }
            .sheet(isPresented: $scriptureShown) {
                ScriptureSheet(model: model, render: render, placesInPlan: true) { id in addToPlan(id) }
            }
            .sheet(isPresented: $creatingPlan) {
                NewServiceSheet(model: model) { id, startedEmpty in
                    model.currentServiceID = id
                    // An empty plan opens the library search, to fill it
                    // straight away. Once the sheet has gone: one sheet
                    // can't open over another.
                    if startedEmpty {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            libraryPick = LibraryPick(scopes: [.presentations])
                        }
                    }
                }
            }
            .sheet(isPresented: $controlsShown) {
                if let controls {
                    ShowControlsPanel(model: model, controls: controls)
                        .frame(width: 380, height: 480)
                        .safeAreaInset(edge: .bottom) {
                            HStack { Spacer(); Button("Done") { controlsShown = false }.keyboardShortcut(.defaultAction) }
                                .padding(12)
                        }
                }
            }
            .fileImporter(isPresented: $addingVideo, allowedContentTypes: [.movie, .video, .image], allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result else { return }
                Task { await addMedia(urls) }
            }
    }

    private func appeared() async {
        await model.resident.ready([.service])
        ensurePlanOpeners()
        // Again once the whole library is in, so the slideshow is found
        // (or, on the Mac that runs the service, made).
        model.whenLibraryReady { ensurePlanOpeners() }
        // A plan remembered from a library that's since been wiped.
        if let id = model.currentServiceID, model.resident.services.value(id) == nil {
            model.currentServiceID = nil
        }
    }

    /// Simple Mode (the run-only lock) swaps the whole workspace for the
    /// volunteer view; everything from here down serves both.
    private var face: some View {
        Group {
            if runOnly {
                SimpleModeView(model: model, render: render, controls: controls, layout: layout)
            } else {
                themeRouted
            }
        }
        // Notes from the phone remote's stage view, over either face, and
        // under them a video that couldn't play.
        .overlay(alignment: .top) {
            VStack(spacing: 0) {
                MediaDriveBanner()
                BoothMessageBanner()
                if let controls { MediaProblemBanner(controls: controls) }
            }
        }
        .tint(HopeStyle.blue)
        .preferredColorScheme(.dark)
        // The menu bar's commands (File › New, Import, the Present menu, …)
        // find the library and the show through these.
        .focusedSceneValue(\.libraryModel, model)
        .focusedSceneValue(\.serviceControls, controls)
        .focusedSceneValue(\.presentWorkspaceImport, runOnly ? nil : workspaceImportAction)
        .focusedSceneValue(\.presentLibrarySearch, findInLibraryAction)
        .focusedSceneValue(\.presentNewSlide, mode == .present && !runOnly ? Self.presentNewSlideAction : nil)
        .focusedSceneValue(\.presentScripture, runOnly ? nil : MenuAction("scripture") { scriptureShown = true })
        .focusedSceneValue(\.presentAddToPlan, addToPlanAction)
        .focusedSceneValue(\.presentSimpleMode, runOnly || layout == nil ? nil : MenuAction("simpleMode") { requestSimpleMode() })
        .environment(\.runOnly, runOnly)
        .sheet(item: $simpleModePIN) { flow in
            // The first time only: the passcode that will let someone out again.
            PasscodeSheet(flow: flow, verify: { _ in false }) { pin in
                layout?.setPIN(pin)
                layout?.enterRunOnly()
            }
        }
        .confirmationDialog("Switch to Simple Mode?", isPresented: $confirmingSimpleMode) {
            Button("Simple Mode") { layout?.enterRunOnly() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Volunteers can run the slides but not change anything. Leaving Simple Mode asks for the passcode.")
        }
    }

    /// The full app: the plans and library, the slides and every screen,
    /// with the top bar over them in the title bar's place (the window
    /// keeps an empty toolbar so the traffic lights sit centred on it); the
    /// search opens over all of it.
    ///
    /// The bar is laid over the split view rather than stacked above it.
    /// AppKit runs the split view's columns up under the title bar whatever
    /// SwiftUI's frame says, and the slides' backdrop, which fills its safe
    /// area, then painted over a bar stacked above: the bar was laid out
    /// but never seen (0.22.0). Over the split view it's drawn last, and the
    /// columns' content already starts below the title bar.
    private var workspace: some View {
        splitView
            .safeAreaInset(edge: .top, spacing: 0) {
                if isFullScreen { Color.clear.frame(height: TopBarMetrics.height) }
            }
            .overlay(alignment: .top) {
                topBar
                    .ignoresSafeArea(.container, edges: .top)
            }
            .toolbar(removing: .title)
            .background(TopBarWindowChrome { isFullScreen = $0 })
            .overlay { TopBarSearchOverlay(search: search, namespace: searchSpace) }
            .onAppear {
                search.perform = { result, add in searchChose(result, add: add) }
                MainWindowPlacement.placeOnceReady()
            }
            // Simple Mode takes the window: a search left open would keep the keys.
            .onDisappear { search.close() }
            .focusedSceneValue(\.presentSongSearch, MenuAction("songs") { songSearchShown = true })
            .focusedSceneValue(\.presentPoints, MenuAction("points") { pointsShown = true })
            .focusedSceneValue(\.presentSermonImport, MenuAction("sermon") { importSermon() })
    }

    private var splitView: some View {
        // Every column gets a fixed minimum and is free to shrink inside it:
        // content that reports its own changing minimum size makes the split
        // view re-run constraints forever, and AppKit then ends the app.
        NavigationSplitView(columnVisibility: $columns) {
            // Close to the plan panel's width, so item names read in Edit as
            // they do in Present; at 220 only the icons and cues were left. Only Edit
            // uses this column; Present and Schedule have the plan panel
            // instead, so nothing is built here for them.
            Group {
                if mode == .edit { sidebar() } else { Color.clear }
            }
            .frame(minWidth: 300, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .clipped()
            .navigationSplitViewColumnWidth(min: 300, ideal: 300, max: ShellMetrics.planWidthRange.upperBound)
            // The top bar has its own sidebar button in Edit.
            .toolbar(removing: .sidebarToggle)
        } detail: {
            // The docked panels sit beside the slides at fixed widths in a
            // plain HStack rather than as split-view columns or an inspector:
            // next to a two-column split, an inspector's size negotiation
            // never settles and AppKit ends the app. Folded and peeking, they
            // float over the slides and take no room from them.
            //
            // Docked, each is a card inset from the window's edge by the
            // same gap the floating pieces keep, below the title bar, so its
            // header never crowds the traffic lights. Each panel is one view
            // over the whole area (see MorphingPanel): the bubble, the peek
            // and the docked card are its one shape, so a pin grows the
            // bubble into the column, and the HStack only keeps the column's
            // room clear.
            HStack(spacing: 0) {
                if planDocked {
                    Color.clear.frame(width: planWidth + ShellMetrics.inset)
                }
                slidesArea
                if screensDocked {
                    Color.clear.frame(width: ShellMetrics.screensWidth + ShellMetrics.inset)
                }
            }
            // The slides make room for a docked panel at once, in a single
            // layout, while the panel's shape grows over the change. Letting
            // the page reflow on every frame of the spring (its grid, its
            // cards' frames, its scroll anchoring) is what made pinning
            // stutter.
            .transaction(value: [planDocked, screensDocked]) { $0.animation = nil }
            .overlay(alignment: .topLeading) {
                if panelsShown { planPanelView }
            }
            .overlay(alignment: .topTrailing) {
                if screensMenuShown, let render { screensPanelView(render) }
            }
            .background { ShellBackdrop() }
            // Edit folds the left column away so the slide canvas gets the
            // room; Present and Schedule bring it back.
            .onChange(of: modeRaw, initial: true) {
                syncSidebar()
                planBox.update { $0.dismissPeek() }
                screensBox.update { $0.dismissPeek() }
            }
            .onChange(of: model.selectedEntryID) { syncSidebar() }
            .onChange(of: planBox.isPinned) { _, pinned in planPinnedStored = pinned }
            .onChange(of: screensBox.isPinned) { _, pinned in screensPinnedStored = pinned }
            .onChange(of: planPinnedStored) { _, pinned in
                planBox.run(planBox.update { $0.setPinned(pinned) }, reduceMotion: reduceMotion)
            }
            .onChange(of: screensPinnedStored) { _, pinned in
                screensBox.run(screensBox.update { $0.setPinned(pinned) }, reduceMotion: reduceMotion)
            }
            .navigationTitle(model.currentServiceID.flatMap { model.resident.services.value($0)?.name } ?? "Screens")
        }
        // View › Pin Plan / Pin Screens and their shortcuts.
        .focusedSceneValue(\.planPanelToggle, panelsShown ? MenuAction("planPanel") { togglePanel(.plans) } : nil)
        .focusedSceneValue(\.screensPanelToggle, screensMenuShown ? MenuAction("screensPanel") { togglePanel(.screens) } : nil)
    }

    // MARK: Panels (Present and Schedule)

    /// Edit gives the editor the room; Present and Schedule have the panels.
    private var panelsShown: Bool { mode != .edit }
    private var screensMenuShown: Bool { panelsShown && render != nil }
    private var planFloats: Bool { panelsShown && !planBox.isPinned }
    private var screensFloat: Bool { screensMenuShown && !screensBox.isPinned }
    private var planDocked: Bool { panelsShown && planBox.isPinned }
    private var screensDocked: Bool { screensMenuShown && screensBox.isPinned }

    private func panelBox(_ side: ShellPanel.Side) -> ShellPanelBox {
        side == .plans ? planBox : screensBox
    }

    /// The View menu, its shortcut, or a toolbar button. The pointer isn't
    /// on the bubble, so nothing has been built for the open panel yet:
    /// it's built first and the shape grows a moment later, so building and
    /// the first frames of motion don't land together.
    private func togglePanel(_ side: ShellPanel.Side) {
        let box = panelBox(side)
        let reduced = reduceMotion
        let toggle = {
            let wait = withAnimation(HopeMotion.bubble(reduced: reduced)) { box.update { $0.toggle() } }
            box.run(wait, reduceMotion: reduced)
        }
        guard box.panel.needsContentBeforePin else { return toggle() }
        box.update { $0.buildContent() }
        Task { @MainActor in
            // Long enough for the window to draw the built content once.
            try? await Task.sleep(for: .milliseconds(20))
            toggle()
        }
    }

    /// The bubble, the strip, or a panel's pin. The pointer is on the
    /// panel, so its content was built when the pointer arrived.
    private func clickPanel(_ side: ShellPanel.Side) {
        let box = panelBox(side)
        let now = ProcessInfo.processInfo.systemUptime
        let wait = withAnimation(HopeMotion.bubble(reduced: reduceMotion)) { box.update { $0.click(at: now) } }
        box.run(wait, reduceMotion: reduceMotion)
    }

    /// The slides, with the control bar over them. The bubble, the strip
    /// and their peeking cards float over this from the window's overlays.
    private var slidesArea: some View {
        center
            .frame(minWidth: 320, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            // The media bin sits under the plan, which shrinks to make room
            // and stays where media can be dropped on it.
            .safeAreaInset(edge: .bottom, spacing: 0) { MediaDrawer(model: model, roomHeight: slidesAreaHeight) }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { slidesAreaHeight = $0 }
            // The page stays between the docked columns, so nothing on it
            // draws over their edges; above and below it still scrolls on
            // under the bubble and the control bar.
            .clipShape(SideClip())
            .animation(HopeMotion.ui(reduced: reduceMotion), value: modeRaw)
            // The whole-plan page scrolls to an item instead of
            // swapping views, and its selection moves as it scrolls.
            .animation(HopeMotion.ui(reduced: reduceMotion), value: wholePlanShown ? nil : itemID)
            // Room at the top for the bubble and the strip, so the first row
            // of slides isn't under them; the page scrolls up beneath.
            .safeAreaInset(edge: .top, spacing: 0) {
                Color.clear
                    .frame(height: ShellMetrics.band(planFloats: planFloats, screensFloat: screensFloat))
                    .allowsHitTesting(false)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
            // Listening is never a secret: a red bar across the top
            // of the slides for as long as a microphone is open. Under it,
            // files being imported and the plan loading into memory, on
            // every page. The floating panels sit below both.
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    LiveListeningBar()
                    ActivityBar(model: model)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    planBox.floatingTop = height
                    screensBox.floatingTop = height
                }
            }
            .animation(HopeMotion.ui(reduced: reduceMotion), value: LiveAssist.shared.listening)
    }

    /// The control bar centred under the slides, and in Present the slide
    /// size at the right. On a clear background: the page scrolls beneath.
    /// What fits is decided from the measured width of the slides, not by
    /// trying layouts, so a resize can't make it flip back and forth.
    @ViewBuilder
    private var bottomBar: some View {
        if panelsShown {
            let sizeWanted = mode == .present && model.currentServiceID != nil
            let side = SlideSizeControl.width + 8
            let sizeShown = sizeWanted && bottomBarWidth >= ShowControlBar.width(controls) + side
            let balanced = sizeShown && bottomBarWidth >= ShowControlBar.width(controls) + side * 2
            HStack(spacing: 8) {
                // Balances the slide size control, so the bar stays centred.
                if balanced { Color.clear.frame(width: SlideSizeControl.width, height: 1) }
                Spacer(minLength: 0)
                if let controls { ShowControlBar(controls: controls) }
                Spacer(minLength: 0)
                if sizeShown { SlideSizeControl().glassChip() }
            }
            .padding(.horizontal, ShellMetrics.inset)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width - ShellMetrics.inset * 2 } action: { width in
                let rounded = (width / 8).rounded(.down) * 8
                if rounded != bottomBarWidth { bottomBarWidth = rounded }
            }
            // The audio check floats over the slides, right, above this bar:
            // it never takes the window from the operator.
            .overlay(alignment: .bottomTrailing) {
                if let prompt = model.audioLevelPrompt {
                    AudioLevelCard(model: model, prompt: prompt)
                        .padding(.trailing, ShellMetrics.inset)
                        .alignmentGuide(.bottom) { $0[.bottom] + 52 }
                        .transition(.opacity)
                }
            }
        }
    }

    // MARK: The plan panel

    private var currentPlan: Service? {
        model.currentServiceID.flatMap { model.resident.services.value($0) }
    }

    private var planHandle: PlanHandle {
        PlanHandle(model: model, controls: controls, selection: selection)
    }

    /// The bubble when folded, the whole panel when peeking or docked: one
    /// shape that grows from the one into the other.
    private var planPanelView: some View {
        MorphingPanel(
            box: planBox, name: "plan",
            foldedWidth: ShellMetrics.bubbleWidth, foldedHeight: ShellMetrics.bubbleHeight,
            foldedRadius: ShellMetrics.bubbleHeight / 2, openWidth: planWidth,
            resize: ShellPanelResize(width: planWidth, range: ShellMetrics.planWidthRange) { planWidthSetting = $0 }
        ) {
            Button { clickPanel(.plans) } label: {
                planHandle
                    .padding(.horizontal, 10)
                    .frame(width: ShellMetrics.bubbleWidth, height: ShellMetrics.bubbleHeight)
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .help("The plan. Point at it to look, click to keep it open\(KeyMapStore.shared.map.helpKeys(for: .toggleSidebar)).")
            .popover(isPresented: addShown(.bubble), arrowEdge: .bottom) { addPopover }
        } open: {
            planPanelContent(pinned: planBox.isPinned)
        }
    }

    /// The plan panel, peeking or docked: the playlists to choose from (or
    /// the library), then the open one's items on a card of their own.
    private func planPanelContent(pinned: Bool) -> some View {
        sidebar(pinned: pinned)
    }

    // MARK: The screens panel

    private func screensColumn(_ render: RenderContext, pinned: Bool) -> some View {
        MonitorsPanel(
            render: render, liveKey: controls?.liveSlideID,
            onPin: { clickPanel(.screens) }, pinned: pinned,
            controls: controls,
            onEditStage: { editStageDisplay() },
            onEditVideoStage: { editStageDisplay(StageLayouts.videoID) })
    }

    /// The strip when folded, the whole column when peeking or docked, as
    /// one shape. Only the face that shows draws its previews.
    private func screensPanelView(_ render: RenderContext) -> some View {
        MorphingPanel(
            box: screensBox, name: "screens", trailing: true,
            foldedWidth: nil, foldedHeight: ShellMetrics.stripHeight,
            foldedRadius: ShellMetrics.stripRadius, openWidth: ShellMetrics.screensWidth
        ) {
            HStack(spacing: 0) {
                Button { clickPanel(.screens) } label: {
                    ScreensStrip(
                        render: render, controls: controls,
                        screens: MonitorsPanel.shownScreens(render: render, setup: ShowSetup.shared, hiddenList: hiddenScreens))
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help("The screens. Point at them to look, click to keep them open\(KeyMapStore.shared.map.helpKeys(for: .toggleRightPanels)).")
                // Folded, Clear All stays one click away.
                if let controls {
                    ClearAllBar(controls: controls, compact: true)
                        .padding(.trailing, 10)
                }
            }
        } open: {
            screensColumn(render, pinned: screensBox.isPinned)
        }
    }

    // MARK: Add to Plan

    /// Where the Add to Plan popover opens from: the panel's header, the
    /// bubble while the plan is folded, or the plan's own header in Edit.
    enum AddAnchor { case header, bubble, sidebar }

    private var canAddToPlan: Bool { !runOnly && model.currentServiceID != nil }

    /// Where the popover goes when it's asked for from the menu or ⌥⌘N.
    private var addAnchorNow: AddAnchor {
        if mode == .edit { return .sidebar }
        return planBox.panel.mode == .collapsed ? .bubble : .header
    }

    private var addToPlanAction: MenuAction? {
        guard canAddToPlan else { return nil }
        return MenuAction("addToPlan") { addAnchor = addAnchorNow }
    }

    private func addShown(_ anchor: AddAnchor) -> Binding<Bool> {
        Binding(
            get: { addAnchor == anchor },
            set: { shown in if !shown, addAnchor == anchor { addAnchor = nil } })
    }

    private var addPopover: some View {
        AddToPlanPopover { choice in
            addAnchor = nil
            add(choice)
        }
    }

    /// Everything lands after the selected item (or at the end) and is
    /// selected. A new song opens in the song editor; a new presentation
    /// starts empty and stays here, where its page offers to add slides.
    private func add(_ choice: AddToPlanChoice) {
        guard let planID = model.currentServiceID else { return }
        switch choice {
        case .song: newSongShown = true
        case .presentation: addPresentation(planID, kind: .deck)
        case .slideshow: addPresentation(planID, kind: .slideshow)
        case .scripture: scriptureShown = true
        case .media: libraryPick = LibraryPick(scopes: [.media])
        case .header: addHeader(planID)
        case .messageNotes: notesPlanID = planID
        case .library: libraryPick = LibraryPick(scopes: [])
        }
    }

    /// Simple Mode from the toolbar or View menu: the first time sets the
    /// passcode (the same one Settings › Run-Only uses), after that it asks
    /// once so a stray click doesn't lock the booth.
    private func requestSimpleMode() {
        guard let layout else { return }
        if layout.hasPIN {
            confirmingSimpleMode = true
        } else {
            simpleModePIN = .set
        }
    }

    // MARK: Sidebar — plans or the library, then the plan's items

    /// Two places that can't be taken for each other: the playlists to
    /// choose from at the top, on the panel itself, and the playlist that's
    /// open below them, on a blue card with its name in a pill. `pinned` is
    /// nil in Edit, whose sidebar has no pin.
    private func sidebar(pinned: Bool? = nil) -> some View {
        VStack(spacing: 0) {
            chooserHeader(pinned: pinned)
            if !runOnly {
                topPanePicker
                Group {
                    switch topPane {
                    case .plans: planList
                    case .library: LibrarySidebar(model: model, render: render, layout: layout, controls: controls)
                    }
                }
                .frame(height: topPane == .plans ? 210 : 300)
            }
            currentPlanCard
                .frame(maxHeight: .infinity)
                .padding(.horizontal, 8)
                .padding(.top, runOnly ? 0 : 10)
                .padding(.bottom, 8)

            // Saved live inputs wait for the microphone answer; Screens never
            // raises the prompt by itself (see AudioInputInventory).
            if AudioInputInventory.shared.needsMicrophoneAccess {
                MicrophoneAccessBanner()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .transition(.opacity)
            }
        }
    }

    /// The top line: what the list under it is for, New Playlist and the
    /// pin. The words pin or fold the panel, as the pin does.
    @ViewBuilder
    private func chooserHeader(pinned: Bool?) -> some View {
        if pinned != nil || !runOnly {
            let title = runOnly ? "Playlist" : topPane == .plans ? "Choose a Playlist" : "Library"
            let help = (pinned == true ? "Fold the plan to a bubble" : "Keep the plan open beside the slides")
                + KeyMapStore.shared.map.helpKeys(for: .toggleSidebar)
            HStack(spacing: 8) {
                if pinned == nil {
                    chooserTitle(title)
                } else {
                    Button { clickPanel(.plans) } label: { chooserTitle(title) }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                        .help(help)
                }
                if !runOnly, topPane == .plans {
                    PanelHeaderButton(symbol: "calendar.badge.plus", tint: HopeStyle.blue, help: "New playlist") {
                        creatingPlan = true
                    }
                }
                if let pinned {
                    PanelHeaderButton(
                        symbol: pinned ? "pin.fill" : "pin", tint: pinned ? HopeStyle.blue : nil, help: help
                    ) { clickPanel(.plans) }
                }
            }
            .padding(.leading, ShellMetrics.rowLeading)
            .padding(.trailing, 12)
            .frame(height: ShellMetrics.headerHeight)
        }
    }

    private func chooserTitle(_ title: String) -> some View {
        HStack(spacing: 0) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private var topPanePicker: some View {
        Picker("Show", selection: $topPane.animation(HopeMotion.ui(reduced: reduceMotion))) {
            Text("Playlists").tag(TopPane.plans)
            Text("Library").tag(TopPane.library)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    private var planList: some View {
        List(selection: Binding(
            get: { model.currentServiceID },
            set: { if let id = $0 { model.currentServiceID = id } }
        )) {
            Section("Upcoming") {
                ForEach(plans.upcoming, id: \.id) {
                    planRow($0).transition(.scale(scale: 0.92, anchor: .top).combined(with: .opacity))
                }
                if plans.upcoming.isEmpty {
                    Text("Nothing planned yet").foregroundStyle(.secondary)
                }
            }
            if !plans.templates.isEmpty {
                Section("Templates") {
                    ForEach(plans.templates, id: \.id) { planRow($0) }
                }
            }
            if !plans.past.isEmpty {
                Section {
                    if pastExpanded {
                        ForEach(plans.past, id: \.id) { planRow($0) }
                    }
                } header: {
                    Button {
                        withAnimation(HopeMotion.ui(reduced: reduceMotion)) { pastExpanded.toggle() }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .rotationEffect(.degrees(pastExpanded ? 90 : 0))
                            Text("Past")
                            Text("\(plans.past.count)").foregroundStyle(.tertiary)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(pastExpanded ? "Hide past plans" : "Show past plans")
                }
            }
        }
        // Inset like the plan's items below, so the two lists' text lines up.
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .font(.system(size: 12))
        .environment(\.defaultMinListRowHeight, 22)
    }

    private func planRow(_ plan: Service) -> some View {
        HStack(spacing: 7) {
            planLogo(plan)
            VStack(alignment: .leading, spacing: 1) {
                Text(plan.name).lineLimit(1)
                    .fontWeight(plan.id == model.currentServiceID ? .semibold : .regular)
                if plan.isTemplate != true, let date = Self.dateLabel(plan.serviceDate) {
                    HStack(spacing: 4) {
                        if plan.id == plans.upcoming.first?.id {
                            NextTag()
                        }
                        Text(date).font(.caption).foregroundStyle(HopeStyle.lightBlue)
                    }
                }
            }
            // The one that's open, on the card below.
            if plan.id == model.currentServiceID {
                Spacer(minLength: 4)
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white, HopeStyle.blue)
                    .help("Open below")
                    .accessibilityLabel("Open")
            }
        }
        .tag(plan.id)
        .contextMenu {
            if !runOnly {
                if plan.isTemplate == true {
                    Button("New Plan from This Template") { newPlan(from: plan) }
                    Button("Stop Using as Template") { model.updateService(plan.id) { $0.isTemplate = nil } }
                } else {
                    Button("Save as Template…") {
                        if TemplateSermonLength.hasMessage(plan, model: model) {
                            templatePlanID = plan.id
                        } else {
                            saveTemplate(from: plan, sermonSeconds: nil)
                        }
                    }
                }
            }
        }
    }

    /// The Hope logo beside a Sunday plan, the Hope Students logo beside a
    /// Wednesday Night one (PlanBrand). The Students mark is one color, drawn
    /// in the text color so it shows in light and dark mode; the Hope mark
    /// keeps its blues.
    private func planLogo(_ plan: Service) -> some View {
        let brand = PlanBrand.of(plan, midweekServiceType: ShepherdSync.shared.midweekServiceType)
        return Image(brand == .students ? "StudentsLogo" : "HopeLogo")
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .foregroundStyle(.primary)
            .frame(width: 20, height: 20)
            .accessibilityLabel(brand == .students ? "Hope Students" : "Hope")
    }

    /// A template copy of a plan: the same order, headers and colors, with
    /// links to the same presentations; a message stays a placeholder.
    private func saveTemplate(from plan: Service, sermonSeconds: Double?) {
        var template = plan
        template.id = UUID().uuidString
        template.name = plan.name + " Template"
        template.isTemplate = true
        template.origin = nil
        template.mxuPlanHexId = nil
        template.mxuPlanVersion = nil
        template.mxuPlanTimes = nil
        template.items = plan.items.map { item in
            var copy = item
            copy.id = UUID().uuidString
            return copy
        }
        // The one thing each template sets for its stage: how long the message runs.
        if let sermonSeconds { TemplateSermonLength.apply(sermonSeconds, to: &template, model: model) }
        model.createInDrive(template)
    }

    /// Next Sunday's plan from a template. Each plan gets a message of its
    /// own (empty, in the template's series) instead of sharing one.
    private func newPlan(from template: Service) {
        let plan = model.plan(
            fromTemplate: template, id: UUID().uuidString,
            date: Self.dayFormatter.string(from: NewServiceSheet.nextSunday())
        ) { item in
            item.itemKind == .presentation && model.presentation(item.refId)
                .map { PresentationTypes.category(of: $0) == PresentationTypes.sermon } == true
        }
        model.createInDrive(plan)
        model.currentServiceID = plan.id
    }

    /// Upcoming plans soonest first, templates, then past plans newest first.
    private var plans: (upcoming: [Service], templates: [Service], past: [Service]) {
        let today = Self.dayFormatter.string(from: .now)
        let everything = Array(model.resident.services.values)
        let templates = everything.filter { $0.isTemplate == true }.sorted { $0.name < $1.name }
        let all = everything.filter { $0.isTemplate != true }
        let upcoming = all.filter { ($0.serviceDate ?? "") >= today || $0.serviceDate == nil }
            .sorted { ($0.serviceDate ?? "9999", $0.name) < ($1.serviceDate ?? "9999", $1.name) }
        let past = all.filter { ($0.serviceDate ?? "9999") < today }
            .sorted { ($0.serviceDate ?? "", $0.name) > ($1.serviceDate ?? "", $1.name) }
        return (upcoming, templates, past)
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static func dateLabel(_ day: String?) -> String? {
        guard let day, let date = dayFormatter.date(from: day) else { return nil }
        return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }

    // MARK: The plan's items

    /// The playlist that's open, set apart from the ones to choose from.
    /// The card isn't clipped: the list keeps clear of its corners instead,
    /// so scrolling it costs no mask.
    private var currentPlanCard: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return planItems
            .padding(.bottom, 8)
            .background(HopeStyle.blue.opacity(0.10), in: shape)
            .overlay { shape.strokeBorder(HopeStyle.blue.opacity(0.45), lineWidth: 1).allowsHitTesting(false) }
    }

    /// The open playlist's name, in color, whatever is picked above.
    private func planPill(_ plan: Service) -> some View {
        HStack(spacing: 8) {
            planLogo(plan)
                .scaleEffect(0.8)
                .frame(width: 24, height: 24)
                .background(.white, in: Circle())
                // The Students mark takes the text color: dark on the white.
                .environment(\.colorScheme, .light)
            Text(plan.name.isEmpty ? "Untitled" : plan.name)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.leading, 6)
        .padding(.trailing, 14)
        .padding(.vertical, 6)
        .background(
            LinearGradient(colors: [HopeStyle.navy, HopeStyle.blue], startPoint: .leading, endPoint: .trailing),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .help(plan.name)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Current playlist: \(plan.name)")
    }

    @ViewBuilder
    private var planItems: some View {
        if let planID = model.currentServiceID, let plan = model.resident.services.value(planID) {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Text("CURRENT PLAYLIST")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(HopeStyle.lightBlue)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if !runOnly {
                        PanelHeaderButton(symbol: "text.book.closed",
                                          help: "This plan's message, sermon series and what every screen shows") {
                            messagePlanID = planID
                        }
                    }
                    if canAddToPlan {
                        // The menu and ⌥⌘N open it here too, from either mode.
                        let anchor: AddAnchor = mode == .edit ? .sidebar : .header
                        PanelHeaderButton(symbol: "plus", tint: HopeStyle.blue, help: "Add to the plan (⌥⌘N)") {
                            addAnchor = anchor
                        }
                        .popover(isPresented: addShown(anchor), arrowEdge: .bottom) { addPopover }
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, 8)
                .padding(.top, 8)
                .padding(.bottom, 6)
                planPill(plan)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
                RunOrderList(
                    model: model, controls: controls, serviceID: planID, render: render,
                    currentItem: RunOrderCurrentItem(Bindable(selection).itemID),
                    // Clicking the item already selected scrolls back to it.
                    onReselect: { if wholePlanShown { presentFocusScroll.reselect() } },
                    planAdds: PlanAddActions(
                        song: { addPresentation(planID, kind: .song) },
                        deck: { addPresentation(planID, kind: .deck) },
                        slideshow: { addPresentation(planID, kind: .slideshow) },
                        media: { addingVideo = true },
                        message: { notesPlanID = planID }))
                .equatable()
            }
        } else {
            HopeEmptyState(title: "No Playlist Open", symbol: "list.bullet.rectangle.portrait",
                           message: "Choose a playlist above, or make a new one.") {
                if !runOnly {
                    Button("New Playlist", systemImage: "plus") { creatingPlan = true }
                        .buttonStyle(.glassProminent)
                        .tint(HopeStyle.blue)
                }
            }
        }
    }

    // MARK: Center

    @ViewBuilder
    private var center: some View {
        switch mode {
        case .present:
            if let planID = model.currentServiceID {
                Group {
                    if showWholePlan {
                        // No background of its own: the window's backdrop shows through.
                        ServiceContinuousView(
                            model: model, render: render, controls: controls,
                            serviceID: planID, focus: selection,
                            focusScroll: focusScrollBox.binding,
                            onShowItem: { showItem($0) })
                            // A new plan starts at its top.
                            .id(planID)
                    } else {
                        ServiceItemDetailView(
                            model: model, render: render, controls: controls, serviceID: planID, itemID: itemID)
                    }
                }
            } else {
                HopeEmptyState(title: "Nothing to Show", symbol: "sparkles.rectangle.stack",
                               message: "Pick a plan in the plan panel.")
            }
        case .edit:
            editor
        case .scheduler:
            SchedulerView(model: model, controls: controls)
        case .media:
            MediaLibraryView(model: model, embedded: true)
        }
    }

    private var wholePlanShown: Bool { mode == .present && showWholePlan }

    // MARK: A slide's Audience and Stage

    /// Back to the slide editor for whatever is selected. A song with no
    /// slides yet opens on its words instead, decided once here (when it is
    /// opened) rather than as its slides come and go: deleting a song's last
    /// slide in the slide editor must not swap editors mid-edit, and Slide
    /// Editor… on an empty song must still go there.
    private func resetEditorFace() {
        stageEdit = nil
        songWordsEditor = false
        guard mode == .edit, model.pendingEditorSlideID == nil, let id = selectedRefID,
              model.indexEntry(id)?.kind == .presentation
        else { return }
        Task { @MainActor in
            guard let deck = await model.presentationsFilled([id])[id],
                  deck.presentationKind == .song, deck.slides.isEmpty,
                  selectedRefID == id, mode == .edit, stageEdit == nil
            else { return }
            songWordsEditor = true
        }
    }

    struct StageEdit: Equatable {
        var presentationID: String
        var slideID: String?
        var layoutID: String
    }

    private func audienceDisplays(_ presentationID: String) -> SlideDisplays {
        let isSong = model.presentation(presentationID)?.presentationKind == .song
        return SlideDisplays(
            showing: .audience,
            choose: { display, slideID in
                if display == .stage { editStage(presentationID, slideID: slideID) }
            },
            openWords: isSong ? { songWordsEditor = true } : nil)
    }

    private func stageDisplays(_ target: StageEdit) -> SlideDisplays {
        let deck = model.presentation(target.presentationID)
        let slide = target.slideID.flatMap { id in deck?.slides.first { $0.id == id } }
        let index = target.slideID.flatMap { id in deck?.slides.firstIndex { $0.id == id } }
        let slideName = slide.map { !$0.name.isEmpty ? $0.name : "Slide \((index ?? 0) + 1)" } ?? "This slide"
        let usualID = model.stageLayoutForSlide(nil, in: target.presentationID)
        let own = slide?.stageLayoutId ?? ""
        let side = SlideDisplays.StageSide(
            slideName: slideName,
            // Its own layout only while that is the one open: a layout since
            // deleted, or the audience screen, reads as Usual.
            slideChoice: own == target.layoutID ? own : "",
            usualName: model.stageLayoutName(usualID),
            layoutName: model.stageLayoutName(target.layoutID),
            setLayout: { id in
                guard let slideID = target.slideID else { return }
                model.updateSlide(presentationID: target.presentationID, slideID: slideID, undoLabel: "Stage Display") {
                    $0.stageLayoutId = id.isEmpty ? nil : id
                }
                editStage(target.presentationID, slideID: slideID, layoutID: id.isEmpty ? usualID : id)
            },
            copyForSlide: {
                guard let slideID = target.slideID else { return }
                Task {
                    let name = "\(deck?.name ?? "Slide") \u{2014} \(slideName) Stage"
                    guard let copy = await model.copyStageLayout(target.layoutID, named: name) else { return }
                    model.updateSlide(presentationID: target.presentationID, slideID: slideID, undoLabel: "Stage Display") {
                        $0.stageLayoutId = copy
                    }
                    stageEdit = StageEdit(presentationID: target.presentationID, slideID: slideID, layoutID: copy)
                }
            })
        return SlideDisplays(
            showing: .stage,
            choose: { display, _ in
                guard display == .audience else { return }
                model.pendingEditorSlideID = target.slideID
                stageEdit = nil
            },
            stage: target.slideID == nil ? nil : side)
    }

    /// Opens the stage layout the slide brings up (or `layoutID`), making a
    /// built-in one from its template the first time.
    private func editStage(_ presentationID: String, slideID: String?, layoutID: String? = nil) {
        let id = layoutID ?? model.stageLayoutForSlide(slideID, in: presentationID)
        let target = StageEdit(presentationID: presentationID, slideID: slideID, layoutID: id)
        guard AppModel.builtInStageLayouts.contains(id) else {
            stageEdit = target
            return
        }
        StageEditorButton.open(model: model, id: id) { _ in stageEdit = target }
    }

    /// The page scrolled to this item by itself (the operator's scroll, or
    /// following the live slide): highlight it in the list without a jump.
    private func showItem(_ id: String) {
        guard wholePlanShown, itemID != id else { return }
        presentFocusScroll.follow(id)
        itemID = id
    }

    @ViewBuilder
    private var editor: some View {
        if let refID = selectedRefID, let entry = model.indexEntry(refID) {
            switch entry.kind {
            // Words & Chords, or cards left unsaved when this song's slides
            // changed under them: those wait here to be kept or dropped.
            case .presentation where (songWordsEditor || SongEditorPending.hasKeptAside(entry.id))
                && model.presentation(entry.id)?.presentationKind == .song:
                SongEditorView(model: model, presentationID: entry.id) { songWordsEditor = false }
                    .id(entry.id)
                    // Opened for cards kept aside: it takes them as it
                    // loads, so it stays open on its own account from here.
                    .onAppear { if !songWordsEditor { songWordsEditor = true } }
            case .presentation where stageEdit?.presentationID == entry.id:
                if let stageEdit {
                    SlideEditorView(
                        appModel: model, render: render, presentationID: stageEdit.layoutID,
                        isConfidenceLayout: true, displays: stageDisplays(stageEdit))
                        .id("stage::\(stageEdit.layoutID)::\(model.importReplaceVersion)")
                }
            case .presentation, .theme, .overlay, .confidenceLayout:
                SlideEditorView(
                    appModel: model, render: render, presentationID: entry.id,
                    isTheme: entry.kind == .theme, isOverlay: entry.kind == .overlay,
                    isConfidenceLayout: entry.kind == .confidenceLayout,
                    displays: entry.kind == .presentation ? audienceDisplays(entry.id) : nil)
                    .id("\(entry.id)::\(model.importReplaceVersion)")
            case .media, .audio:
                MediaEditorView(model: model, entry: entry).id(entry.id)
            default:
                InspectorView(model: model, entry: entry).frame(maxWidth: 560)
            }
        } else {
            HopeEmptyState(title: "Nothing to Edit", symbol: "pencil.and.scribble",
                           message: "Pick an item in the plan, or something in the library.",
                           colors: [HopeStyle.amber, HopeStyle.stagePurple])
        }
    }

    /// The split view's sidebar is Edit's alone, and Edit folds it away when
    /// something is open, so the slide canvas gets the room. Present and
    /// Schedule keep it folded: their plan is the plan panel. `columns` only
    /// reads the state: setting it grew the window by the column's width
    /// each time the column came back, while the split view's own toggle
    /// doesn't.
    private func syncSidebar() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            let fold = mode != .edit || selectedRefID != nil
            let hidden = columns == .detailOnly
            guard fold != hidden else { return }
            toggleSidebar()
        }
    }

    /// Shows or folds the split view's sidebar in one step. Its own toggle
    /// slides it, and that slide puts every list in the window in AppKit's
    /// live resize. A list taken out meanwhile (the plan panel's, on the way
    /// to Edit) lays its rows out once more as it goes, on a view graph
    /// that's already gone, and SwiftUI ends the app.
    private func toggleSidebar() {
        let window = NSApp.keyWindow ?? NSApp.mainWindow
        guard let split = window?.contentView.flatMap(Self.splitController(in:)),
              let sidebar = split.splitViewItems.first(where: { $0.behavior == .sidebar }) else {
            NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil)
            return
        }
        sidebar.isCollapsed.toggle()
    }

    /// The controller of the window's split view, found from the views: the
    /// window itself answers `toggleSidebar`, so asking the responder chain
    /// for it never returns the controller.
    private static func splitController(in view: NSView) -> NSSplitViewController? {
        if let split = view as? NSSplitView, let controller = split.delegate as? NSSplitViewController,
           controller.splitViewItems.contains(where: { $0.behavior == .sidebar }) {
            return controller
        }
        for child in view.subviews {
            if let found = splitController(in: child) { return found }
        }
        return nil
    }

    /// The plan item chosen, else the library item chosen.
    private var selectedRefID: String? {
        if let planID = model.currentServiceID, let itemID,
           let item = model.resident.services.value(planID)?.items.first(where: { $0.id == itemID }), !item.refId.isEmpty {
            return item.refId
        }
        return model.selectedEntryID
    }

    // MARK: Top bar

    private var topBar: some View {
        let fit = TopBarFit.at(barWidth)
        return TopBar(
            fit: fit, height: TopBarMetrics.height, modeRaw: $modeRaw, render: render, controls: controls,
            searchOpen: search.shown, namespace: searchSpace, onSearch: { openSearch() },
            plan: planToggle, screens: screensToggle,
            actions: TopBarActions(
                theme: { openPlanTheme() },
                scripture: { scriptureShown = true },
                media: { toggleMedia() }),
            themes: {
                ThemeGalleryView(
                    model: model, render: render,
                    planThemeID: model.currentServiceID.flatMap { model.resident.services.value($0)?.sermonThemeId }
                        ?? model.slideBuilding.sermonThemeId,
                    open: { editTheme($0) },
                    newTheme: { if let id = model.createEntity(in: .themes) { editTheme(id) } },
                    newFromImage: { themeFromImage = true })
            },
            prism: { PrismCuePalette(model: model) },
            scriptureMenu: { bibleMenuItems },
            more: { moreMenuItems })
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                let rounded = (width / 8).rounded(.down) * 8
                if rounded != barWidth { barWidth = rounded }
            }
    }

    /// Present and Schedule: pin or fold the plan panel. Edit: show or hide
    /// the split view's sidebar, whose own button the bar replaces.
    private var planToggle: TopBarToggle? {
        if mode == .edit {
            return TopBarToggle(
                title: "Sidebar", systemImage: "sidebar.left", on: columns != .detailOnly,
                help: "Show or hide the plans and the library"
            ) { toggleSidebar() }
        }
        guard panelsShown else { return nil }
        let pinned = planBox.isPinned
        return TopBarToggle(
            title: "Plan", systemImage: "sidebar.left", on: pinned,
            help: (pinned ? "Fold the plan to a bubble" : "Keep the plan open beside the slides")
                + KeyMapStore.shared.map.helpKeys(for: .toggleSidebar)
        ) { togglePanel(.plans) }
    }

    private var screensToggle: TopBarToggle? {
        guard screensMenuShown else { return nil }
        let pinned = screensBox.isPinned
        return TopBarToggle(
            title: "Screens", systemImage: "sidebar.right", on: pinned,
            help: (pinned ? "Fold the screens to the strip" : "Keep the screens open beside the slides")
                + KeyMapStore.shared.map.helpKeys(for: .toggleRightPanels)
        ) { togglePanel(.screens) }
    }

    /// The media library, and back to the mode it was opened from.
    /// Media opens the media bin under the plan rather than leaving it, so
    /// a background can be dragged straight onto a slide or the plan. Media
    /// as a mode of its own (a saved choice from before) goes back to
    /// where the operator was, with the bin open.
    private func toggleMedia() {
        if mode == .media {
            modeRaw = modeBeforeMedia == AppMode.media.rawValue ? AppMode.present.rawValue : modeBeforeMedia
            mediaBinOpen = true
            return
        }
        withAnimation(.easeOut(duration: 0.2)) { mediaBinOpen.toggle() }
    }

    /// With a plan open, Sermon imports its message notes (as Add to Plan ›
    /// Message Notes does); without one, into the presentation being edited.
    private func importSermon() {
        if let planID = model.currentServiceID {
            notesPlanID = planID
        } else {
            sermonLibraryShown = true
        }
    }

    /// Slides a builder made: the builder has already added them to the
    /// plan when asked, so this selects that item, or opens them in Edit.
    private func showBuilt(_ id: String) {
        if let item = currentPlan?.items.first(where: { $0.refId == id }) {
            itemID = item.id
        } else if mode == .edit {
            itemID = nil
            model.openInEditor(entryID: id)
        }
    }

    /// Everything not used every minute of a service lives in one menu:
    /// Schedule (also its own button in the bar) and the slide builders
    /// first, then the rest.
    @ViewBuilder
    private var moreMenuItems: some View {
        if !runOnly {
            Button("Schedule", systemImage: "calendar") { modeRaw = AppMode.scheduler.rawValue }
            Button("Start Time…", systemImage: "calendar.badge.clock") { schedulePlanID = model.currentServiceID }
                .disabled(model.currentServiceID == nil)
            Divider()
            Button("Song Search…", systemImage: "music.note") { songSearchShown = true }
            Button("Sermon Points…", systemImage: "list.bullet.rectangle") { pointsShown = true }
            Button("Import Sermon Notes…", systemImage: "doc.text.magnifyingglass") { importSermon() }
            Divider()
        }
        if let planID = model.currentServiceID, !runOnly {
            Button("Message & Series…", systemImage: "text.book.closed") { messagePlanID = planID }
        }
        if !runOnly {
            Button("Edit Pre-Service Slides…", systemImage: "rectangle.stack") { editPreServiceSlides() }
            Button("Service Day…", systemImage: "sunrise") { serviceDayShown = true }
        }
        if !runOnly { Menu("Bible Theme", systemImage: "book") { bibleThemeItems } }
        if !runOnly, layout != nil {
            Button("Simple Mode…", systemImage: "lock") { requestSimpleMode() }
        }
        if controls != nil {
            Button("Timers & Macros…", systemImage: "timer") { controlsShown = true }
        }
        if !runOnly { Button("Lower Thirds…", systemImage: "rectangle.bottomthird.inset.filled") { ScreensByTypeRouter.shared.shown = true } }
        Divider()
        Button("Screen Setup…", systemImage: "display.2") { openWindow(id: "outputs") }
        Button("Edit Stage Display…", systemImage: "rectangle.inset.filled.and.person.filled") { editStageDisplay() }
        Button("Edit Video Stage…", systemImage: "play.rectangle") { editStageDisplay(StageLayouts.videoID) }
        if !runOnly {
            Divider()
            Button("Assistant", systemImage: "sparkles") { openWindow(id: "assistant") }
        }
    }

    /// The bar's Theme: the plan's series theme in the editor, as the first
    /// item of its menu does; with no series theme, the theme library.
    private func openPlanTheme() {
        let seriesID = model.currentServiceID.flatMap { model.resident.services.value($0)?.sermonThemeId }
            ?? model.slideBuilding.sermonThemeId
        if let seriesID, model.indexEntry(seriesID) != nil {
            editTheme(seriesID)
        } else if let first = model.entries(of: .theme)
            .min(by: { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) {
            editTheme(first.id)
        } else {
            topPane = .library
            model.switchLibrarySection(.themes)
        }
    }

    // MARK: Search

    private func openSearch() {
        search.open(model: model, plan: currentPlan, reduceMotion: reduceMotion)
    }

    private func toggleSearch() {
        search.toggle(model: model, plan: currentPlan, reduceMotion: reduceMotion)
    }

    /// A plan item shows on the Present page, scrolled to (as a click in the
    /// plan list does); a library item opens in the editor, or with ⌘Return
    /// goes into the plan after the selected item.
    private func searchChose(_ result: TopBarSearchResult, add: Bool) {
        switch result.target {
        case .planItem(let id):
            modeRaw = AppMode.present.rawValue
            if itemID == id {
                if wholePlanShown { presentFocusScroll.reselect() }
            } else {
                itemID = id
            }
        case .library(let entry):
            if add {
                addEntry(entry)
            } else {
                itemID = nil
                model.openInEditor(entryID: entry.id)
                modeRaw = AppMode.edit.rawValue
            }
        }
    }

    /// The slide builders' sheets, from the top bar and the File menu.
    private var builderRouted: some View {
        workspace
            .sheet(isPresented: $songSearchShown) {
                SongSearchSheet(model: model, render: render) { showBuilt($0) }
            }
            .sheet(isPresented: $serviceDayShown) {
                ServiceDaySheet(model: model, scheduler: nil)
            }
            .sheet(isPresented: $pointsShown) {
                PointSlidesSheet(
                    model: model, render: render, target: SlideTarget.current(model: model, editor: slideEditor)
                ) { showBuilt($0) }
            }
            .sheet(isPresented: $sermonLibraryShown) {
                SermonImportSheet(model: model, target: SlideTarget.current(model: model, editor: slideEditor)) { showBuilt($0) }
            }
    }

    // MARK: Pre-service and countdown

    /// What the pass below depends on: the upcoming plans, the templates
    /// and the Service Day setup's slideshow.
    private var planOpenersKey: [String] {
        let current = plans
        let day = model.slideBuilding.serviceDay
        // Item counts too: a re-sync that adds an item after the Walkout
        // moves it back to the end.
        // And the day: a plan coming within a week gets its countdown video
        // (CountdownRotation).
        return [ScheduleMath.localDayString(Date(), calendar: .current)]
            + current.upcoming.map { "\($0.id):\($0.items.count)" } + ["|"] + current.templates.map(\.id)
            + ["|", day?.preServicePresentationId ?? "", day?.transitionPresentationId ?? "",
               day?.walkoutPresentationId ?? ""]
    }

    /// The upcoming plans, plus the open one when it's dated earlier: a
    /// plan being looked at, or run again, opens with the slideshow too.
    /// Other past plans are left as they were shown.
    private func openerPlans(_ current: (upcoming: [Service], templates: [Service], past: [Service])) -> [Service] {
        guard let id = model.currentServiceID, let open = model.resident.services.value(id), open.isTemplate != true,
              !current.upcoming.contains(where: { $0.id == id })
        else { return current.upcoming }
        return [open] + current.upcoming
    }

    /// Every upcoming plan (and the open one) and template opens with the
    /// shared pre-service slideshow (see PreServiceSlides), and every one of
    /// those plans that isn't a template with a countdown after it. An item the
    /// plan already has that is one (Shepherd's "Pre-Service" or
    /// "COUNTDOWN", or one linked to the slideshow or a countdown video) is
    /// marked as it; otherwise the plan gets the item, unless it was taken
    /// out of that plan. With no slideshow yet, one is made.
    private func ensurePlanOpeners() {
        guard !runOnly else { return }
        let current = plans
        let upcoming = openerPlans(current)
        model.ensurePlanOpeners(upcoming: upcoming, templates: current.templates, isCountdownLink: isCountdownLink)
        // Shepherd's Announcements or Closing with nothing to link to yet,
        // or plans with no Transition to put before the message: make the
        // shared presentations, then link them.
        let needing = upcoming + current.templates
        if !model.sharedSlotsToMake(for: needing).isEmpty {
            Task {
                guard await model.makeSharedPresentationsIfNeeded(for: needing) else { return }
                ensurePlanOpeners()
            }
        }
        // Hope Students plans get their own Transition, copied from Sunday's.
        if model.studentsTransitionNeeded(for: needing) {
            Task {
                guard await model.makeStudentsTransitionIfNeeded(for: needing) else { return }
                ensurePlanOpeners()
            }
        }
        guard model.preServiceSlideshowID() == nil else { return }
        Task {
            guard await model.makePreServiceSlideshowIfNeeded() != nil else { return }
            ensurePlanOpeners()
        }
    }

    /// Edit Pre-Service Slides in the More menu: the shared slideshow in
    /// the editor, made first when the library has none.
    private func editPreServiceSlides() {
        Task {
            guard let id = await model.makePreServiceSlideshowIfNeeded() else { return }
            ensurePlanOpeners()
            itemID = nil
            model.openInEditor(entryID: id)
            modeRaw = AppMode.edit.rawValue
        }
    }

    /// Linked to a video in Media › Countdowns, or to a presentation named
    /// Countdown.
    private func isCountdownLink(_ item: ServiceItem) -> Bool {
        guard !item.refId.isEmpty else { return false }
        switch item.itemKind {
        case .media: return ServiceCountdown.isCountdownFolder(model.media(item.refId)?.folder)
        case .presentation: return model.entry(item.refId).map { ServiceCountdown.looksLikeCountdown($0.name) } == true
        default: return false
        }
    }

    // MARK: Bible

    /// The top bar's Scripture button adds a passage on a click; its
    /// right-click holds listening and the Bible theme, which can change
    /// while a passage is up.
    @ViewBuilder
    private var bibleMenuItems: some View {
        let assist = LiveAssist.shared
        Button("Add Scripture…") { scriptureShown = true }
        Divider()
        if assist.listening {
            Button("Stop Listening", systemImage: "mic.slash") { assist.stop() }
        } else {
            Button("Listen for Scripture", systemImage: "mic") {
                assist.showsAutomatically = true
                Task { await assist.startSermon() }
            }
        }
        Divider()
        Section("Bible Theme") { bibleThemeItems }
    }

    /// Also in More, where it can be found without the right-click.
    @ViewBuilder
    private var bibleThemeItems: some View {
        // Unset means the built-in Scripture theme, which is what new passages use.
        let current = model.slideBuilding.scriptureThemeId ?? BasicTemplates.scriptureThemeID
        ForEach(bibleThemes, id: \.id) { theme in
            Button {
                setBibleTheme(theme.id)
            } label: {
                if theme.id == current { Label(theme.name, systemImage: "checkmark") } else { Text(theme.name) }
            }
        }
    }

    /// Themes to show scripture in: full-screen designs, not their lower thirds.
    private var bibleThemes: [LibraryIndex.Entry] {
        model.entries(of: .theme)
            .filter { !$0.name.localizedCaseInsensitiveContains("lower third") }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The default for new passages, and the passage on screen now takes it too.
    private func setBibleTheme(_ themeID: String) {
        model.updateSlideBuilding { $0.scriptureThemeId = themeID }
        if let live = controls?.state.liveSlide?.presentation,
           PresentationTypes.category(of: live) == PresentationTypes.bible {
            model.applyTheme(to: live.id, themeID: themeID)
        }
    }

    // MARK: Themes

    /// Every theme, one click from the editor: this plan's series first,
    /// since that's the one most often adjusted, then the rest by name. The
    /// top bar's Theme button, and Themes in More.
    @ViewBuilder
    /// The workspace, with More › Themes › New Theme from Image… and the
    /// requests from sheets that made or picked a theme to open it in the
    /// editor. Kept out of `body`, whose chain of modifiers is already as
    /// long as the compiler will check.
    private var themeRouted: some View {
        builderRouted
            .sheet(isPresented: $themeFromImage) {
                ThemeFromImageSheet(model: model) { id in editTheme(id) }
            }
            .sheet(isPresented: $newSongShown) {
                NewSongSheet { title, lyrics in addSong(title: title, lyrics: lyrics) }
            }
            .sheet(item: $libraryPick) { pick in
                if let planID = model.currentServiceID {
                    LibrarySearchSheet(
                        model: model, serviceID: planID, initialScopes: pick.scopes,
                        onAdd: { addEntry($0) },
                        onImportFile: pick.scopes == [.media] ? {
                            // Once the sheet has gone: the file panel can't open over it.
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { addingVideo = true }
                        } : nil)
                }
            }
            .onChange(of: ThemeEditorRouter.shared.requests) { _, _ in
                if let id = ThemeEditorRouter.shared.themeID { editTheme(id) }
            }
    }

    /// Opens the theme in the editor, in place of whatever plan item was open.
    private func editTheme(_ id: String) {
        itemID = nil
        model.openInEditor(entryID: id)
        modeRaw = AppMode.edit.rawValue
    }

    // MARK: Stage display

    /// The current mode's stage layout, or the one named (the Video layout).
    private func editStageDisplay(_ layoutID: String? = nil) {
        StageEditorButton.open(model: model, id: layoutID) { id in
            itemID = nil
            model.openInEditor(entryID: id)
            modeRaw = AppMode.edit.rawValue
        }
    }

    private func addToPlan(_ presentationID: String) {
        guard let planID = model.currentServiceID else { return }
        let name = model.indexEntry(presentationID)?.name ?? "Scripture"
        append(ServiceItem(id: UUID().uuidString, itemKind: .presentation, name: name, refId: presentationID), to: planID)
    }

    // MARK: Adding to the plan

    enum NewKind { case song, deck, slideshow, message }

    private func addHeader(_ planID: String) {
        let item = ServiceItem(id: UUID().uuidString, itemKind: .header, name: "New Section", refId: "")
        append(item, to: planID)
    }

    /// A new presentation with no slides yet, added after the selected item
    /// (or at the end of the plan) and selected. A song opens in the song
    /// editor, where its words go; any other kind stays where it is, and
    /// its empty page offers to add slides.
    private func addPresentation(_ planID: String, kind: NewKind, name songName: String? = nil) {
        let name: String
        var presentation = Presentation(
            id: UUID().uuidString, name: "", presentationKind: .deck, themeId: "", slides: [])
        switch kind {
        case .song:
            name = songName ?? "New Song"
            presentation.presentationKind = .song
            presentation.category = PresentationTypes.worship
            presentation.themeId = model.slideBuilding.lyricsImportThemeId ?? BasicTemplates.worshipThemeID
        case .deck:
            name = "New Presentation"
        case .slideshow:
            name = "New Slideshow"
            presentation.autoAdvance = AutoAdvance(delaySeconds: 8, loopToStart: true)
        case .message:
            name = "Message"
            presentation.category = PresentationTypes.sermon
            presentation.themeId = model.resident.services.value(planID)?.sermonThemeId
                ?? model.slideBuilding.sermonThemeId ?? BasicTemplates.pointsThemeID
            let id = presentation.id
            model.updateService(planID) { $0.messagePresentationId = id }
        }
        presentation.name = name
        model.createInDrive(presentation)
        append(ServiceItem(id: UUID().uuidString, itemKind: .presentation, name: name, refId: presentation.id), to: planID)
        if kind == .song { modeRaw = AppMode.edit.rawValue }
    }

    /// New Song from Add to Plan. Words pasted in become its slides, read
    /// the way a dropped SongSelect or ChordPro file is; with none, it's an
    /// empty song. Either way it opens in the song editor.
    private func addSong(title: String, lyrics: String) {
        guard let planID = model.currentServiceID else { return }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lyrics.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            addPresentation(planID, kind: .song, name: title.isEmpty ? nil : title)
            return
        }
        let song = LyricsFetcher.shared.importText(lyrics, title: title.isEmpty ? "New Song" : title, model: model)
        if !title.isEmpty, song.name != title {
            model.updatePresentation(song.id) { $0.name = title }
        }
        append(ServiceItem(id: UUID().uuidString, itemKind: .presentation, name: title.isEmpty ? song.name : title, refId: song.id), to: planID)
        modeRaw = AppMode.edit.rawValue
    }

    /// Something picked from the library, after the selected item.
    private func addEntry(_ entry: LibraryIndex.Entry) {
        guard let planID = model.currentServiceID else { return }
        let kind: ServiceItemKind? = switch entry.kind {
        case .presentation: .presentation
        case .media: .media
        case .audio: .audio
        case .playlist: .playlist
        default: nil
        }
        guard let kind else { return }
        append(ServiceItem(id: UUID().uuidString, itemKind: kind, name: entry.name, refId: entry.id), to: planID)
        model.markUsed(entry.id)
    }

    private func addMedia(_ urls: [URL]) async {
        guard let planID = model.currentServiceID else { return }
        for id in await model.importFiles(urls) {
            let name = model.media(id)?.name ?? "Video"
            append(ServiceItem(id: UUID().uuidString, itemKind: .media, name: name, refId: id), to: planID)
        }
    }

    private func append(_ item: ServiceItem, to planID: String) {
        let after = itemID
        model.updateService(planID) { plan in
            let index = after.flatMap { id in plan.items.firstIndex { $0.id == id } }.map { $0 + 1 } ?? plan.items.count
            plan.items.insert(item, at: index)
        }
        itemID = item.id
    }
}

/// A plain id for sheet(item:).
struct IdentifiedID: Identifiable, Hashable {
    let id: String
}

/// The library sheet opened from Add to Plan, and which kinds it starts on.
struct LibraryPick: Identifiable {
    let id = UUID()
    let scopes: Set<LibrarySection>
}

enum AddToPlanChoice {
    case song, presentation, scripture, media, header, slideshow, messageNotes, library
}

/// Add to Plan: the four things most often added, large, then the rest.
/// Whatever is chosen goes in after the selected item.
struct AddToPlanPopover: View {
    let choose: (AddToPlanChoice) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add to Plan")
                .font(.headline)
            libraryButton
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    tile("New Song", kind: .song, .song)
                    tile("New Presentation", kind: .presentation, .presentation)
                }
                GridRow {
                    tile("Scripture", symbol: "book.fill", color: HopeStyle.lightBlue, .scripture)
                    tile("Media", kind: .video, .media)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 2) {
                row("Header", symbol: "textformat", .header)
                row("Slideshow", symbol: "play.rectangle.on.rectangle", .slideshow)
                row("Message Notes…", symbol: "text.book.closed", .messageNotes)
            }
            Text("Goes after the selected item.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 280)
    }

    /// What's added most: a presentation already in the library. Search,
    /// then click each one to add; the search stays open for the next.
    private var libraryButton: some View {
        Button { choose(.library) } label: {
            HStack(spacing: 10) {
                Image(systemName: "books.vertical.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(HopeStyle.blue.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text("From the Library").font(.callout.weight(.medium))
                    Text("Presentations, songs and media").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func tile(_ title: String, kind: HopeStyle.ItemKind, _ choice: AddToPlanChoice) -> some View {
        tile(title, symbol: kind.symbol, color: kind.color, choice)
    }

    private func tile(_ title: String, symbol: String, color: Color, _ choice: AddToPlanChoice) -> some View {
        Button { choose(choice) } label: {
            VStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(color.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                Text(title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func row(_ title: String, symbol: String, _ choice: AddToPlanChoice) -> some View {
        Button { choose(choice) } label: {
            Label(title, systemImage: symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .frame(height: 28)
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(AddRowStyle())
    }
}

/// A popover row that lights on hover, like a menu item.
private struct AddRowStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                Color.primary.opacity(configuration.isPressed ? 0.12 : hovering ? 0.07 : 0),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .onHover { hovering = $0 }
    }
}

/// New Song from Add to Plan: a title and, if they're to hand, the words.
/// Pasted SongSelect or ChordPro text keeps its sections; plain lines are
/// split into slides. Left empty, the song editor takes it from there.
struct NewSongSheet: View {
    let add: (_ title: String, _ lyrics: String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var lyrics = ""
    @FocusState private var titleFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Song").font(.headline)
            TextField("Title", text: $title)
                .textFieldStyle(.roundedBorder)
                .focused($titleFocused)
            TextEditor(text: $lyrics)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(4)
                .frame(height: 220)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(alignment: .topLeading) {
                    if lyrics.isEmpty {
                        Text("Paste or type the words (optional)")
                            .foregroundStyle(.tertiary)
                            .padding(.top, 4)
                            .padding(.leading, 9)
                            .allowsHitTesting(false)
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.separator))
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add Song") {
                    add(title, lyrics)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty
                    && lyrics.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 440)
        .onAppear { titleFocused = true }
    }
}

/// A video that couldn't play and was taken off the screens, or media whose
/// file isn't on this Mac yet. It stays until someone dismisses it, so a
/// look back at the booth screen still finds it.
private struct MediaProblemBanner: View {
    let controls: ServiceControls
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack {
            if let problem = controls.mediaProblem {
                HStack(alignment: .center, spacing: 14) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(HopeStyle.amber)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(problem.fileMissing ? "File not on this Mac" : "Video can\u{2019}t play")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(problem.fileMissing
                             ? "\u{201C}\(problem.name)\u{201D} hasn\u{2019}t reached this Mac yet, so it can\u{2019}t be shown."
                             : "\u{201C}\(problem.name)\u{201D} couldn\u{2019}t play on this Mac and was taken off the screens.")
                            .font(.system(size: 17, weight: .semibold))
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button("Dismiss") { controls.dismissMediaProblem() }
                        .controlSize(.large)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .frame(maxWidth: 640)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(HopeStyle.amber, lineWidth: 2))
                .shadow(radius: 12, y: 4)
                .padding(.top, 10)
                .transition(.move(edge: .top).combined(with: .opacity))
                .id(problem.id)
            }
        }
        .animation(HopeMotion.ui(reduced: reduceMotion), value: controls.mediaProblem?.id)
    }
}

/// Asks for the microphone only when the person clicks, so the prompt never
/// lands on a launch that's still setting up its audio devices.
private struct MicrophoneAccessBanner: View {
    var body: some View {
        Button { AudioInputInventory.shared.requestMicrophoneAccess() } label: {
            Label("Allow Microphone Access", systemImage: "mic.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .tint(nil)
        .help("Live audio inputs are waiting for microphone access")
    }
}

/// Slide size at the bottom of the slides, like ProPresenter's: drag right
/// for bigger slides (fewer to a row), left for more at once. Auto, the
/// default, fits the slides to the page's width; dragging picks a size, and
/// clicking Auto goes back to fitting.
private struct SlideSizeControl: View {
    @HotDefault(SlidesAcross.key) private var slidesAcross = SlidesAcross.fallback
    /// With its chip's padding; the control bar is centred against it.
    static let width: CGFloat = 214

    private var automatic: Bool { SlidesAcross.isAutomatic(slidesAcross) }

    var body: some View {
        let range = SlidesAcross.range
        // While fitting, the thumb sits where an unmeasured page starts
        // rather than at an end, which would read as a choice.
        let shown = automatic ? SlidesAcross.unmeasuredCount : SlidesAcross.clamped(slidesAcross)
        HStack(spacing: 6) {
            Button {
                slidesAcross = SlidesAcross.automatic
            } label: {
                Text("Auto")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(automatic ? Color.white : Color.secondary)
                    .padding(.horizontal, 6)
                    .frame(height: 18)
                    .background(automatic ? HopeStyle.blue : Color.primary.opacity(0.08), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(automatic ? "Fitting the slides to the window" : "Go back to fitting the slides to the window")
            Image(systemName: "square.grid.3x3.fill").font(.system(size: 10))
            Slider(
                value: Binding(
                    // Reversed: the right end is the fewest across, the biggest slides.
                    get: { Double(range.upperBound + range.lowerBound - shown) },
                    set: { raw in
                        let next = SlidesAcross.clamped(range.upperBound + range.lowerBound - Int(raw.rounded()))
                        if next != slidesAcross { slidesAcross = next }
                    }),
                in: Double(range.lowerBound) ... Double(range.upperBound), step: 1)
                .controlSize(.small)
                .frame(width: 110)
                .opacity(automatic ? 0.6 : 1)
            Image(systemName: "square.fill").font(.system(size: 12))
        }
        .foregroundStyle(.secondary)
        .help("Slide size")
    }
}

private extension View {
    /// A small floating control over the slides, as tall as the control bar.
    func glassChip() -> some View {
        padding(.horizontal, 12)
            .frame(height: ShowControlBar.height)
            .glassEffect(.regular, in: Capsule())
    }
}

/// Clips only at the left and right: the slides page keeps scrolling on
/// under the floating pieces above and below it.
private struct SideClip: Shape {
    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY - 10_000, width: rect.width, height: rect.height + 20_000))
    }
}


/// The plan bubble's words: the plan, and the item the show is on, else the
/// one chosen in the list. Reads the selection and the live item itself, so
/// a pick or a fire redraws this and not the window.
private struct PlanHandle: View {
    let model: AppModel
    let controls: ServiceControls?
    let selection: PlanPageFocus

    var body: some View {
        let plan = model.currentServiceID.flatMap { model.resident.services.value($0) }
        let item = plan.flatMap { plan in
            controls?.liveContextID.flatMap { live in plan.items.first { $0.id == live } }
                ?? selection.itemID.flatMap { id in plan.items.first { $0.id == id } }
        }
        PlanBubbleLabel(
            planName: plan?.name,
            itemName: item.map { $0.name.isEmpty ? "Untitled" : $0.name },
            kind: item.map { HopeStyle.kind(of: $0, presentation: $0.itemKind == .presentation ? model.presentation($0.refId) : nil) })
    }
}

/// Whether the page has already scrolled to the selected item, kept where
/// changing it doesn't re-run the window: every pick marks the item it
/// scrolled to. Only a reselect (a click on the item already selected) is
/// observed, by the page's PlanPageReselectFollow.
@MainActor @Observable final class PresentFocusScrollBox {
    @ObservationIgnored private(set) var core = PresentFocusScroll()
    private(set) var reselects = 0

    func set(_ value: PresentFocusScroll) {
        core = value
        if reselects != value.reselects { reselects = value.reselects }
    }

    var binding: Binding<PresentFocusScroll> {
        Binding(
            get: { [self] in
                _ = reselects
                return core
            },
            set: { [self] in set($0) })
    }
}
