import PresenterCore
import RenderEngine
import SlideScene
import SwiftUI

/// The whole plan on one page. The selected item reaches the page through
/// `PlanPageFocus` rather than as a value: the page and every grid and tile
/// on it used to be rebuilt each time the selection moved (a plan-list
/// click, the page following the live slide), which is what made the glide
/// to an item stutter. Now only the views that act on the selection run.
struct ServiceContinuousView: View {
    let model: AppModel
    let render: RenderContext?
    let controls: ServiceControls?
    let serviceID: String

    let focusItemID: String?

    @Binding var focusScroll: PresentFocusScroll

    /// The item the page has come to by itself (the operator's scroll, or
    /// following the live slide), for the plan list to highlight.
    var onShowItem: ((String) -> Void)? = nil

    @State private var focus: PlanPageFocus
    /// The caller's own selection object, when it has one: nothing to
    /// mirror, and the caller doesn't re-run when the selection moves.
    private let sharedFocus: PlanPageFocus?

    /// The page's coordinate spaces, for the views on it that measure
    /// themselves.
    static let scrollSpace = ServiceContinuousPage.scrollSpace
    static let contentSpace = ServiceContinuousPage.contentSpace

    init(
        model: AppModel, render: RenderContext?, controls: ServiceControls?, serviceID: String,
        focusItemID: String?, focusScroll: Binding<PresentFocusScroll>, onShowItem: ((String) -> Void)? = nil
    ) {
        self.model = model
        self.render = render
        self.controls = controls
        self.serviceID = serviceID
        self.focusItemID = focusItemID
        _focusScroll = focusScroll
        self.onShowItem = onShowItem
        // The first selection is there before the page appears, so it opens
        // on the item without a glide.
        _focus = State(initialValue: PlanPageFocus(itemID: focusItemID))
        sharedFocus = nil
    }

    init(
        model: AppModel, render: RenderContext?, controls: ServiceControls?, serviceID: String,
        focus: PlanPageFocus, focusScroll: Binding<PresentFocusScroll>, onShowItem: ((String) -> Void)? = nil
    ) {
        self.model = model
        self.render = render
        self.controls = controls
        self.serviceID = serviceID
        focusItemID = nil
        _focusScroll = focusScroll
        self.onShowItem = onShowItem
        _focus = State(initialValue: focus)
        sharedFocus = focus
    }

    var body: some View {
        ServiceContinuousPage(
            model: model, render: render, controls: controls, serviceID: serviceID,
            focus: sharedFocus ?? focus, focusScroll: $focusScroll, onShowItem: onShowItem)
            // Rebuilt only for another plan or library; the parent re-running
            // (a fire, a selection) leaves it alone.
            .equatable()
            .onChange(of: focusItemID, initial: true) { _, id in
                if sharedFocus == nil, focus.itemID != id { focus.itemID = id }
            }
    }
}

/// The item selected in the plan list, for the page to scroll to.
@MainActor @Observable
final class PlanPageFocus {
    var itemID: String?

    init(itemID: String? = nil) {
        self.itemID = itemID
    }
}

/// Runs `onChange` when the selection moves. A view of its own so that
/// only it, not the page, depends on the selection.
struct PlanPageFocusFollow: View {
    let focus: PlanPageFocus
    let onChange: (String?) -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: focus.itemID) { _, id in onChange(id) }
    }
}

struct ServiceContinuousPage: View, Equatable {
    let model: AppModel
    let render: RenderContext?
    let controls: ServiceControls?
    let serviceID: String

    let focus: PlanPageFocus

    @Binding var focusScroll: PresentFocusScroll

    var onShowItem: ((String) -> Void)? = nil

    /// The closure and the binding are left out: they reach the same state
    /// whichever pass of the parent made them.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.model === b.model && a.render === b.render && a.controls === b.controls
            && a.serviceID == b.serviceID && a.focus === b.focus
    }

    private var focusItemID: String? { focus.itemID }

    // From HotDefaults, not @AppStorage: that re-ran the page, every grid on
    // it, on any write to UserDefaults (the stage mode, on each new item).
    private var roundedCorners: Bool { HotDefaults.shared.roundedCorners }
    private var hideScopedBackgrounds: Bool { HotDefaults.shared.hideScopedBackgrounds }
    private var legibleText: Bool { HotDefaults.shared.legibleText }
    private var slidesAcross: Int { HotDefaults.shared.slidesAcross }

    @Environment(\.runOnly) private var runOnly
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool

    @State private var deleteRequests = 0

    @State private var clipboardRequests = SlideClipboardRequests()

    @State private var mediaMenuState = MediaCueMenuState()
    @State private var playlistDropTarget: PlaylistDropTarget?
    /// The countdown being dragged over with a video it can take.
    @State private var countdownDropItemID: String?

    @State private var viewportHeight: CGFloat = 0

    /// Each card's header height, for the scroll actions that keep a slide
    /// clear of its stuck header. The card itself keeps its own in
    /// `StickySection`: one dictionary here, read by every card as it was
    /// built, re-ran every card on the page (grids and tiles with them)
    /// whenever any header changed height, as it does on each plan click.
    @State private var headerHeights = HeaderHeightBox()

    /// The page's width, for the media rows' automatic slides across (the
    /// slide grids measure their own).
    @State private var pageWidth: CGFloat = 0

    /// Add Slide for a presentation with no slides: there is no grid to
    /// answer New Slide, so the page asks.
    @State private var emptyDeckNewSlide: EmptyDeckNewSlide?

    /// From Media Library… for a presentation with no slides.
    @State private var emptyDeckMedia: MediaSlideTarget?

    /// The livestream question for slides just made from media here.
    @State private var livestreamPrompt: LivestreamPromptRequest?
    /// The presentation whose screens are being set, from its tags.
    @State private var presentationScreens: PresentationScreensTarget?
    /// The item whose Actions panel is open from its header's bolt.
    @State private var actionsTarget: PlanItemActionsTarget?

    /// The selection box dragged across the page, from any empty space.
    @State private var pageMarquee = PageMarquee()

    /// The page's side margin; the slide grids reach their marquee over it.
    /// 24 keeps the first column clear of the window edge on the booth's
    /// screen; 12 read as cramped there.
    static let pageMargin: CGFloat = 24

    /// The items the operator picked in the plan list, for LiveSlideFollow.
    @State private var picks = PresentPicks()
    /// Where a plan-list pick moves the page. Set, never read, here: a
    /// ScrollViewReader's scrollTo only took effect when the page's body ran
    /// again, and that rebuilt every grid on it.
    @State private var pageScroll = PlanPageScroll()

    static let scrollSpace = "presentScroll"

    static let contentSpace = "presentContent"

    private struct FirePosition {
        let itemID: String
        let presentation: Presentation
        let arrangementId: String?
        let occurrence: Int
        let slide: Slide
    }

    var body: some View {
        let _ = BodyMeter.tick(.serviceContinuous)
        let _ = PlanPageCauses.note(listVersion: model.listVersion)
        if let service = try? model.service(serviceID) {
            let positions = firePositions(service)
            // Every item, hidden ones too: a hidden video can still be live.
            let order = service.items.map(\.id)

            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    GeometryReader { viewport in
                        ScrollView {

                            VStack(alignment: .leading, spacing: 0) {

                                let rows = presentRows(service)

                                let _ = PresentCardFrames.shared.show(rows)
                                ForEach(rows, id: \.presentRowIdentity) { item in
                                    itemSection(item, proxy: proxy)
                                        // Its place in the content, which a
                                        // scroll doesn't change; where it is
                                        // on screen follows from contentOrigin.
                                        .onGeometryChange(for: CGRect.self) { geo in
                                            geo.frame(in: .named(Self.contentSpace))
                                        } action: { frame in
                                            PresentCardFrames.shared.noteDoc(item.id, frame)
                                        }
                                }
                            }

                            // No hit-testing while the operator scrolls.
                            .overlay { PageScrollShield() }
                            .padding(.horizontal, Self.pageMargin)
                            .padding(.bottom, 12)

                            .background(alignment: .topLeading) {
                                PresentScrollWatch().frame(width: 1, height: 1)
                            }
                            // Empty space anywhere on the page (the margins,
                            // between items, beside a short row) starts a
                            // selection box over the slides of every item.
                            .background {
                                Color.clear
                                    .contentShape(Rectangle())
                                    .gesture(pageMarquee.gesture(in: .named(Self.contentSpace), enabled: !runOnly))
                            }
                            // The box in its own view: it changes on every
                            // mouse move of the drag.
                            .overlay(alignment: .topLeading) { PageMarqueeBox(marquee: pageMarquee) }
                            .environment(\.pageMarquee, pageMarquee)
                            .coordinateSpace(name: Self.contentSpace)
                            // The one measurement a scroll changes.
                            .onGeometryChange(for: CGPoint.self) { geo in
                                geo.frame(in: .named(Self.scrollSpace)).origin
                            } action: { origin in
                                PresentCardFrames.shared.contentOrigin = origin
                            }
                        }
                        .coordinateSpace(name: Self.scrollSpace)
                        // Applied in a view of its own: here, each pick's
                        // scroll (a write to the position) re-ran this
                        // GeometryReader's content, every card on the page.
                        .modifier(PlanPageScrollPosition(pageScroll: pageScroll))
                        .inputRegion("present")
                        .onAppear {
                            viewportHeight = viewport.size.height
                            PresentCardFrames.shared.viewportHeight = viewport.size.height
                            pageWidth = viewport.size.width
                        }
                        .onChange(of: viewport.size.height) { _, height in
                            viewportHeight = height
                            PresentCardFrames.shared.viewportHeight = height
                        }

                        .onChange(of: viewport.size.width) { _, width in
                            PresentCardFrames.shared.keepPlace(because: "width")
                            pageWidth = width
                        }
                        .onChange(of: slidesAcross) { _, _ in
                            PresentCardFrames.shared.keepPlace(because: "slides across")
                        }
                    }
                    .background(PlanPageFocusFollow(focus: focus) { id in
                        // The page moving the selection itself (following the
                        // live slide, the operator's scroll) marks the item
                        // first; anything else is the operator's pick. Read
                        // before scrollToFocus, which marks it too. Only a
                        // pick moves where New Slide and paste go: the live
                        // slide moving on must not take a paste with it.
                        let followed = focusScroll.honoredItemID == id
                        if !followed { picks.pick(id) }
                        scrollToFocus(id, reason: "selection", proxy: proxy, service: service)
                        if !followed { pointNewSlide(at: id) }
                    })

                    // Read in a view of its own: the page reading the shell's
                    // scroll state re-ran it (and every grid) on each pick.
                    .background(PlanPageReselectFollow(focusScroll: $focusScroll) {
                        picks.pick(focusItemID)
                        scrollToFocus(focusItemID, reason: "reselect", proxy: proxy, service: service)
                        pointNewSlide(at: focusItemID)
                    })
                    .onAppear {

                        scrollToFocus(focusItemID, reason: "appear", proxy: proxy, service: service)
                    }
                }
                .focusable()
                .focused($focused)
                .focusEffectDisabled()
                .onPresentFireKeys {
                    fireStep($0, positions, order: order)
                    controls?.noteKeyboardFire()
                }
                #if DEBUG || MXU_PERF_HOOKS
                .onReceive(NotificationCenter.default.publisher(for: PerfHooks.fireNext)) { _ in
                    DiagnosticsStore.shared.note("perf.fire", detail: controls?.liveContextID ?? "-")
                    fireStep(1, positions, order: order)
                    controls?.noteKeyboardFire()
                }
                #endif

                .background(KeyboardFireFollow(controls: controls) { revealLive(service) })
                // Everything else that puts a slide up: the remote, Anthem,
                // a slide's own timing, a click.
                .background(LiveSlideFollow(controls: controls, picks: picks) { followLive($0, service) })

                .onDeleteCommand { deleteRequests += 1 }
                .onSlideClipboardKeys(active: focused) { clipboardRequests.take($0) }
            }
            .onAppear {
                focused = true
                PresentCardFrames.shared.onOperatorScroll = onShowItem
            }

            .onChange(of: model.listVersion) {
                controls?.refreshNextSlide()
            }
            .onChange(of: NewSlideRouter.shared.requests) { _, _ in newSlideForEmptyDeck(service) }
            .sheet(item: $emptyDeckNewSlide) { target in
                NewSlideSheet(appModel: model, render: render, deckThemeId: target.themeId, startsWithThemes: true) { choice in
                    model.insertSlide(
                        target.presentationID,
                        slide: choice.slide(sectionId: nil, deckThemeId: target.themeId),
                        afterSlideID: target.afterSlideID)
                }
            }
            .sheet(item: $emptyDeckMedia) { target in
                MediaSlidePickerSheet(model: model) { mediaIDs in
                    addMediaSlides(mediaIDs, to: target.presentationID, after: target.afterSlideID)
                }
            }
            .sheet(item: $livestreamPrompt) { LivestreamPromptSheet(model: model, request: $0) }
            .sheet(item: $presentationScreens) { PresentationScreensSheet(model: model, presentationID: $0.id) }
            .sheet(item: $actionsTarget) { PlanItemActionsSheet(model: model, serviceID: serviceID, itemID: $0.id) }
            .mediaCueSheets(model: model, state: mediaMenuState)
            // The page sits on the window's dark backdrop and paints no
            // background of its own, so it reads as dark whatever the Mac's
            // appearance.
            .environment(\.colorScheme, .dark)
        } else {
            ContentUnavailableView(
                "No Service", systemImage: "calendar",
                description: Text("Choose a service to present.")
            )
            .environment(\.colorScheme, .dark)
        }
    }

    /// Space under each item before the next one's hairline.
    private static let itemGap: CGFloat = 28

    private static var hairline: some View {
        Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1)
    }

    @ViewBuilder
    private func itemSection(_ item: ServiceItem, proxy: ScrollViewProxy) -> some View {
        switch item.itemKind {
        case .header:
            if item.isHidden {
                Rectangle()
                    .fill((headerTint(item) ?? Color(nsColor: .separatorColor)).opacity(0.45))
                    .frame(height: 1)
                    .padding(.top, 4)
                    .padding(.bottom, 14)
                    .id(item.id)
            } else {
                // A solid band in the header's color, as in the plan list
                // and ProPresenter's playlist.
                Text(item.name)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(GroupColor.text(onHex: item.colorHex))
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                    .background(
                        headerTint(item) ?? HopeStyle.navy.opacity(0.85),
                        in: RoundedRectangle.standard(CornerStandard.element)
                    )
                    .padding(.top, 4)
                    .padding(.bottom, 14)
                    .id(item.id)
            }
        case .info:

            Section {
                // Anything but a song waiting for its words gets the same
                // "+" tile an empty presentation has.
                if !runOnly, item.mxuSongTitle == nil {
                    unlinkedTile(item)
                }
            } header: {
                CardRefresh(model: model) { unlinkedCard(item) }
            }
        case .presentation:
            stickySection(item) {
                CardRefresh(model: model) { presentationBodyFresh(item) }
            } header: {
                CardRefresh(model: model) { presentationHeaderFresh(item, proxy: proxy) }
            }
        case .media:
            stickySection(item) {
                CardRefresh(model: model) { mediaCardBody(item) }
            } header: {
                CardRefresh(model: model) {
                    cardHeader(item) {
                        if let media = model.media(item.refId) {
                            mediaContext(media)
                        }
                    } leading: {
                        if item.isCountdown == true, !runOnly {
                            CountdownVideoMenu(model: model, planID: serviceID, item: item)
                                .fixedSize()
                        }
                    }
                    .contextMenu { mediaQuickMenu(item) }

                    .id("mediaHeaderMenu|\(item.id)|\(model.media(item.refId) == nil)")
                }
            }
        case .audio:
            stickySection(item) {
                CardRefresh(model: model) { audioCardBody(item) }
            } header: {
                CardRefresh(model: model) {
                    cardHeader(item) {
                        let isLive = controls?.state.liveAudio
                            .contains { $0.audioItemId == item.refId } ?? false
                        playStopChip(
                            isLive: isLive,
                            help: isLive ? "Stop" : "Play"
                        ) {
                            if isLive {
                                controls?.stopAudio(audioItemID: item.refId)
                            } else if let audioItem = model.audio(item.refId) {
                                controls?.fire(audioItem: audioItem)
                            }
                        }
                    }
                }
            }
        case .playlist:
            stickySection(item) {
                CardRefresh(model: model) { playlistCardBody(item) }
            } header: {
                CardRefresh(model: model) {
                    cardHeader(item) {
                        if let playlist = try? model.playlist(item.refId) {
                            let isLive = controls?.state.liveAudio
                                .contains { $0.playlistId == playlist.id } ?? false
                            Text("\(playlist.entries.count) tracks")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            playStopChip(
                                isLive: isLive,
                                help: isLive ? "Stop the playlist" : "Play the playlist"
                            ) {
                                if isLive {
                                    controls?.stopAudio(playlistID: playlist.id)
                                } else {
                                    controls?.fire(playlist: playlist)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func playStopChip(
        isLive: Bool, help: String, action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 4) {
            Image(systemName: isLive ? "stop.fill" : "play.fill")
                .font(.system(size: 8, weight: .semibold))
            Text(isLive ? "Stop" : "Play")
                .font(.caption.weight(.medium))
        }
        .foregroundStyle(isLive ? Color.green : .secondary)
        .padding(.horizontal, 9)
        .frame(height: 22)
        .background(
            Color.primary.opacity(0.06),
            in: RoundedRectangle.standard(CornerStandard.element)
        )
        .overlay(
            RoundedRectangle.standard(CornerStandard.element)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .help(help)
    }

    @ViewBuilder
    private func playlistCardBody(_ item: ServiceItem) -> some View {
        if let playlist = try? model.playlist(item.refId) {
            let isLive = controls?.state.liveAudio
                .contains { $0.playlistId == playlist.id } ?? false

            VStack(spacing: 2) {

                if let player = controls?.audio.player(forPlaylist: playlist.id) {
                    AudioTransportControls(model: model, player: player) { EmptyView() }
                    AudioScrubBar(player: player, showsTimes: true)
                        .padding(.bottom, 6)
                }
                ForEach(playlist.entries, id: \.id) { track in
                    playlistTrackRow(track, in: playlist, isLive: isLive)
                }
                if !runOnly {
                    cardAddTrackRow(playlist)
                }
            }
            .padding(.top, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) {

                if playlistDropTarget?.playlistID == playlist.id,
                   playlistDropTarget?.beforeEntryID == nil {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color(nsColor: .controlAccentColor))
                        .frame(height: 2)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 6)
                }
            }
            .dropDestination(for: String.self) { payloads, _ in
                !runOnly && dropOnPlaylist(playlist, payloads: payloads, before: nil)
            } isTargeted: { targeted in
                playlistDropTarget = targeted
                    ? PlaylistDropTarget(playlistID: playlist.id, beforeEntryID: nil)
                    : (playlistDropTarget?.beforeEntryID == nil ? nil : playlistDropTarget)
            }
            .padding(.bottom, Self.itemGap)
        }
    }

    struct PlaylistDropTarget: Equatable {
        let playlistID: String
        let beforeEntryID: String?
    }

    private func dropOnPlaylist(
        _ playlist: Playlist, payloads: [String], before entryID: String?
    ) -> Bool {
        playlistDropTarget = nil
        let changed = model.handlePlaylistDrop(
            playlist.id, payloads: payloads, beforeEntryID: entryID
        )
        if changed { controls?.audio.playlistDocumentChanged() }
        return changed
    }

    private func playlistTrackRow(
        _ track: PlaylistEntry, in playlist: Playlist, isLive: Bool
    ) -> some View {
        let isCurrent = controls?.audio.player(forPlaylist: playlist.id)?.currentEntryID == track.id
        return Button {
            controls?.fire(playlist: playlist, startAt: track.id)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isCurrent ? "waveform" : "music.note")
                    .font(.system(size: 9))
                    .foregroundStyle(isCurrent ? Color.green : Color.secondary.opacity(0.6))
                    .frame(width: 14)
                Text(model.entry(track.refId)?.name ?? track.refId)
                    .font(.caption)
                    .foregroundStyle(isCurrent ? .primary : .secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if isCurrent, let player = controls?.audio.player(forPlaylist: playlist.id),
                   player.duration > 0 {
                    AudioTimecode(player: player)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else if let seconds = playlistTrackSeconds(track) {
                    Text(timecode(seconds))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            isCurrent ? Color.green.opacity(0.10) : Color.clear,
            in: RoundedRectangle.standard(CornerStandard.element)
        )
        .help("Play the playlist starting here")
        .contextMenu {
            if !runOnly {
                Button("Remove from Playlist", role: .destructive) {
                    model.removePlaylistEntry(playlist.id, entryID: track.id)
                    controls?.audio.playlistDocumentChanged()
                }
            }
        }
        .padding(.vertical, 1)

        .draggablePayload(runOnly ? nil : "pltrk::\(playlist.id)::\(track.id)")
        .dropDestination(for: String.self) { payloads, _ in
            guard !runOnly else { return false }
            return dropOnPlaylist(playlist, payloads: payloads, before: track.id)
        } isTargeted: { targeted in
            playlistDropTarget = targeted
                ? PlaylistDropTarget(playlistID: playlist.id, beforeEntryID: track.id)
                : (playlistDropTarget?.beforeEntryID == track.id ? nil : playlistDropTarget)
        }
        .overlay(alignment: .top) {
            if playlistDropTarget?.playlistID == playlist.id,
               playlistDropTarget?.beforeEntryID == track.id {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color(nsColor: .controlAccentColor))
                    .frame(height: 2)
                    .padding(.horizontal, 4)
            }
        }
    }

    private func cardAddTrackRow(_ playlist: Playlist) -> some View {

        let candidates = model.entries(in: (playlist.playlistKind ?? .audio) == .media ? .media : .audio)
        return Menu {
            ForEach(candidates, id: \.id) { candidate in
                Button(candidate.name) {
                    model.addToPlaylist(playlist.id, itemID: candidate.id)
                    controls?.audio.playlistDocumentChanged()
                }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(.system(size: 9, weight: .medium))
                    .frame(width: 14)
                Text("Add Track")
                    .font(.caption)
                Spacer()
            }
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }

    private func playlistTrackSeconds(_ track: PlaylistEntry) -> Double? {
        switch track.refKind {
        case .audio: model.audio(track.refId)?.durationSeconds
        case .media: model.media(track.refId)?.durationSeconds
        }
    }

    private func audioCardBody(_ item: ServiceItem) -> some View {
        let isLive = controls?.state.liveAudio
            .contains { $0.audioItemId == item.refId } ?? false
        let player = controls?.audio.player(forAudioItem: item.refId)
        return HStack(spacing: 8) {
            Image(systemName: isLive ? "waveform" : "music.note")
                .font(.system(size: 9))
                .foregroundStyle(isLive ? Color.green : Color.secondary.opacity(0.6))
                .frame(width: 14)
            Text(item.name)
                .font(.caption)
                .foregroundStyle(isLive ? .primary : .secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let player, player.duration > 0 {

                AudioScrubBar(player: player, showsTimes: true)
                    .frame(maxWidth: 320)
            } else if let seconds = model.audio(item.refId)?.durationSeconds {
                Text(timecode(seconds))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 32)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isLive ? Color.green.opacity(0.10) : Color.clear,
            in: RoundedRectangle.standard(CornerStandard.element)
        )
        .padding(.top, 4)
        .padding(.bottom, Self.itemGap)
    }

    private func timecode(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    @ViewBuilder
    private func presentationBodyFresh(_ item: ServiceItem) -> some View {

        if let presentation = model.presentation(item.refId) {
            let slides = model.arrangedSlides(presentation, arrangementId: item.arrangementId)
            if presentation.slides.isEmpty {
                // No slides at all: a slide-sized space to drop some into.
                emptyDeckBody(item, presentation)
            } else if slides.isEmpty {
                Text("This arrangement has no slides.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                    .padding(.bottom, Self.itemGap)
            } else {
                presentationCardBody(item, presentation, slides)
            }
        } else {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Loading…")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
        }
    }

    @ViewBuilder
    private func presentationHeaderFresh(_ item: ServiceItem, proxy: ScrollViewProxy) -> some View {

        if let presentation = model.presentation(item.refId) {
            let slides = model.arrangedSlides(presentation, arrangementId: item.arrangementId)
            cardHeader(item) {
                // One count for the whole item instead of a triangle on every tile.
                PresentationIssuesBadge(
                    model: model, serviceID: serviceID, itemID: item.id, presentation: presentation,
                    arrangementId: item.arrangementId, slides: slides,
                    orderNotes: item.mxuArrangementWarnings ?? [])
                CardSlidePosition(controls: controls, itemID: item.id, slideCount: slides.count)
            } leading: {

                if presentation.sections?.isEmpty == false {
                    if runOnly {
                        if let name = activeArrangementName(item, presentation) {
                            Text(name)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        ArrangementPicker(
                            model: model, presentation: presentation,
                            selection: Binding(
                                get: { item.arrangementId },
                                set: { arrangementID in
                                    model.setServiceItemArrangement(
                                        serviceID, itemID: item.id, arrangementID: arrangementID
                                    )
                                }
                            )
                        )
                    }
                }
                if PreServiceSlides.isShared(item) {
                    SharedPreServiceBadge()
                }
                AnthemMismatchBadge(model: model, serviceID: serviceID, itemID: item.id, labeled: true)
                ShepherdNewerChartBadge(model: model, presentationID: presentation.id)
                SongKeyChip(model: model, controls: controls, presentation: presentation)
                SlideShowChip(model: model, controls: controls, presentation: presentation)
                LyricFollowChip(controls: controls, presentation: presentation)
            } accessory: {

                if showsSectionChips(item, presentation) {
                    ArrangementStrip(
                        model: model, presentation: presentation,
                        controls: controls, contextID: item.id,
                        selection: Binding(
                            get: { item.arrangementId },
                            set: { arrangementID in
                                model.setServiceItemArrangement(
                                    serviceID, itemID: item.id, arrangementID: arrangementID
                                )
                            }
                        ),
                        showsPicker: false,
                        planItem: (serviceID, item.id),
                        onJump: { pill in
                            jumpToBlock(item, presentation, slides, pill: pill, proxy: proxy)
                        }
                    )
                }
            }

            .contextMenu {
                if !runOnly {
                    if PreServiceSlides.isShared(item) {
                        Button("Edit Pre-Service Slides\u{2026}") {
                            model.openInEditor(entryID: presentation.id)
                            HotDefaults.setAppMode(.edit)
                        }
                        Divider()
                    }
                    presentationMenu(item, presentation)
                }
            }
        } else {

            cardHeader(item) { EmptyView() }
        }
    }

    /// The section chips help when there's somewhere to jump: an
    /// arrangement, or more than one section in the plain order.
    private func showsSectionChips(_ item: ServiceItem, _ presentation: Presentation) -> Bool {
        guard presentation.sections?.isEmpty == false else { return false }
        if activeArrangementName(item, presentation) != nil { return true }
        return SlideSceneBuilder.arrangementBlockStarts(
            for: presentation, arrangementId: item.arrangementId
        ).count > 1
    }

    @ViewBuilder
    private func presentationMenu(_ item: ServiceItem, _ presentation: Presentation) -> some View {
        SongLyricsMenuItems(model: model, serviceID: serviceID, item: item)
        Button("Add Slide\u{2026}") { requestNewSlide(item) }
        arrangementMenu(item, presentation)
    }

    /// Present has no Add Slide row; this goes through New Slide's router,
    /// so the item's grid (or, with no slides yet, the page) answers.
    private func requestNewSlide(_ item: ServiceItem) {
        NewSlideRouter.shared.route = NewSlideRoute(contextID: item.id)
        NewSlideRouter.shared.request()
    }

    private func newSlideForEmptyDeck(_ service: Service) {
        guard !runOnly, let id = NewSlideRouter.shared.route.contextID,
              let item = service.items.first(where: { $0.id == id && $0.itemKind == .presentation }),
              let presentation = model.presentation(item.refId),
              model.arrangedSlides(presentation, arrangementId: item.arrangementId).isEmpty
        else { return }
        emptyDeckNewSlide = EmptyDeckNewSlide(
            presentationID: presentation.id, themeId: presentation.themeId,
            afterSlideID: presentation.slides.last?.id)
    }

    /// An empty presentation's body: one tile-sized drop area where its
    /// first slide would be, sized like the slide tiles around it.
    private func emptyDeckBody(_ item: ServiceItem, _ presentation: Presentation) -> some View {
        let across = SlidesAcross.resolved(
            slidesAcross, width: pageWidth - Self.pageMargin * 2, spacing: SlideGridMetrics.spacing)
        let row = SlidesAcross.rows(count: 1, across: across)[0]
        let presentationID = presentation.id
        return HStack(alignment: .top, spacing: SlideGridMetrics.spacing) {
            VStack(spacing: SlideGridMetrics.labelGap) {
                EmptySlidesDropArea(
                    aspect: SlideGridMetrics.tileAspect(for: presentation),
                    locked: runOnly,
                    choices: AddSlideChoices(
                        fromTheme: {
                            emptyDeckNewSlide = EmptyDeckNewSlide(
                                presentationID: presentationID, themeId: presentation.themeId, afterSlideID: nil)
                        },
                        fromMedia: {
                            emptyDeckMedia = MediaSlideTarget(presentationID: presentationID, afterSlideID: nil)
                        },
                        blank: {
                            model.insertSlide(
                                presentationID,
                                slide: NewSlideChoice.blank.slide(sectionId: nil, deckThemeId: presentation.themeId),
                                afterSlideID: nil)
                        },
                        browser: { site in
                            model.insertSlide(
                                presentationID,
                                slide: NewSlideChoice.browser(site: site).slide(sectionId: nil, deckThemeId: presentation.themeId),
                                afterSlideID: nil)
                        },
                        camera: { camera in
                            model.insertSlide(
                                presentationID,
                                slide: camera.slide(sectionId: nil, deckThemeId: presentation.themeId),
                                afterSlideID: nil)
                        }
                    ),
                    dropText: { dropOnEmptyDeck($0, presentationID: presentationID) },
                    dropFiles: { urls in
                        Task { @MainActor in
                            await model.importForSlides(urls) { _ = addMediaSlides($0, to: presentationID) }
                        }
                    },
                    breadcrumb: "present.emptyDrop",
                    roundedCorners: roundedCorners
                )
                // The label strip under a slide tile, so the space is a tile's size.
                Color.clear.frame(height: SlideGridMetrics.labelHeight)
            }
            .frame(maxWidth: .infinity)
            ForEach(0 ..< row.fillers, id: \.self) { _ in
                Color.clear.frame(height: 0).frame(maxWidth: .infinity)
            }
        }
        .background {
            // No grid: tell the page so an earlier grid's rows don't stand in
            // for this item when it keeps its place.
            let id = item.id
            Color.clear.onGeometryChange(for: PresentLanding.Grid.self) { proxy in
                PresentLanding.Grid(
                    id: id, top: proxy.frame(in: .named(Self.contentSpace)).minY, rowPitch: 0, across: across, count: 0)
            } action: { grid in
                PresentCardFrames.shared.noteDocGrid(grid)
            }
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, Self.itemGap)
    }

    /// The tile under an item with nothing linked, sized like a slide: the
    /// countdown's "+" offers its videos and takes a video dropped on it;
    /// any other item's "+" makes it a presentation of its own and adds the
    /// slide chosen, and slides or media dropped on it do the same.
    private func unlinkedTile(_ item: ServiceItem) -> some View {
        let across = SlidesAcross.resolved(
            slidesAcross, width: pageWidth - Self.pageMargin * 2, spacing: SlideGridMetrics.spacing)
        let row = SlidesAcross.rows(count: 1, across: across)[0]
        let countdown = item.isCountdown == true
        let planID = serviceID
        return HStack(alignment: .top, spacing: SlideGridMetrics.spacing) {
            VStack(spacing: SlideGridMetrics.labelGap) {
                EmptySlidesDropArea(
                    aspect: 16.0 / 9.0,
                    locked: runOnly,
                    choices: AddSlideChoices(
                        fromTheme: {
                            presentation(for: item) { deck in
                                emptyDeckNewSlide = EmptyDeckNewSlide(
                                    presentationID: deck.id, themeId: deck.themeId, afterSlideID: nil)
                            }
                        },
                        fromMedia: {
                            presentation(for: item) { deck in
                                emptyDeckMedia = MediaSlideTarget(presentationID: deck.id, afterSlideID: nil)
                            }
                        },
                        blank: {
                            presentation(for: item) { deck in
                                model.insertSlide(
                                    deck.id,
                                    slide: NewSlideChoice.blank.slide(sectionId: nil, deckThemeId: deck.themeId),
                                    afterSlideID: nil)
                            }
                        },
                        browser: { site in
                            presentation(for: item) { deck in
                                model.insertSlide(
                                    deck.id,
                                    slide: NewSlideChoice.browser(site: site).slide(sectionId: nil, deckThemeId: deck.themeId),
                                    afterSlideID: nil)
                            }
                        },
                        camera: { camera in
                            presentation(for: item) { deck in
                                model.insertSlide(
                                    deck.id,
                                    slide: camera.slide(sectionId: nil, deckThemeId: deck.themeId),
                                    afterSlideID: nil)
                            }
                        }
                    ),
                    dropText: { payload in
                        if countdown { return model.dropCountdownVideo(payload, on: item, planID: planID) }
                        guard !payload.contains("::") || MediaDrag.isGroup(payload)
                                || SlideBulkEdit.draggedSlide(in: payload) != nil else { return false }
                        presentation(for: item) { deck in _ = dropOnEmptyDeck(payload, presentationID: deck.id) }
                        return true
                    },
                    dropFiles: { urls in
                        if countdown {
                            _ = model.dropCountdownVideoFile(urls, on: item, planID: planID)
                            return
                        }
                        presentation(for: item) { deck in
                            Task { @MainActor in
                                await model.importForSlides(urls) { _ = addMediaSlides($0, to: deck.id) }
                            }
                        }
                    },
                    breadcrumb: "present.unlinkedDrop",
                    menuItems: countdown
                        ? AnyView(CountdownVideoChoices(model: model, planID: planID, item: item)) : nil,
                    hint: countdown ? "Drop the countdown video here" : "Drop slides or media here",
                    plusHelp: countdown ? "Choose this service's countdown video" : "Add a slide",
                    roundedCorners: roundedCorners
                )
                Color.clear.frame(height: SlideGridMetrics.labelHeight)
            }
            .frame(maxWidth: .infinity)
            ForEach(0 ..< row.fillers, id: \.self) { _ in
                Color.clear.frame(height: 0).frame(maxWidth: .infinity)
            }
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, Self.itemGap)
    }

    /// Makes an item with nothing linked a presentation of its own, named
    /// like the item, then hands it on (to add the first slide to).
    private func presentation(for item: ServiceItem, then: @escaping (Presentation) -> Void) {
        let deck = Presentation(
            id: UUID().uuidString, name: item.name, presentationKind: .deck, themeId: "", slides: [])
        let planID = serviceID, itemID = item.id, deckID = deck.id
        Task { @MainActor in
            _ = try? await model.createInDrive(deck).value
            model.updateService(planID) { service in
                guard let index = service.items.firstIndex(where: { $0.id == itemID }),
                      service.items[index].refId.isEmpty else { return }
                service.items[index].itemKind = .presentation
                service.items[index].refId = deckID
            }
            then(deck)
        }
    }

    /// A slide dragged from another presentation is copied in; a picture or
    /// video from the Media library becomes a slide with it as the background.
    private func dropOnEmptyDeck(_ payload: String, presentationID: String) -> Bool {
        guard !runOnly else { return false }
        if let dragged = SlideBulkEdit.draggedSlide(in: payload) {
            return dragged.presentationID != presentationID
                && model.presentationExists(dragged.presentationID)
                && model.copySlide(dragged.slideID, from: dragged.presentationID, to: presentationID)
        }
        let ids = MediaDrag.ids(in: payload).filter { model.media($0) != nil }
        return !ids.isEmpty && addMediaSlides(ids, to: presentationID)
    }

    @discardableResult
    private func addMediaSlides(_ mediaIDs: [String], to presentationID: String, after afterSlideID: String? = nil) -> Bool {
        guard !runOnly else { return false }
        let existing = model.presentation(presentationID)?.slides ?? []
        let made = MediaSlides.make(mediaIDs, model: model, existing: existing)
        let actionRouter = controls?.actionRouter
        if !made.existingLowerThirds.isEmpty {
            model.updateSlides(presentationID: presentationID, undoLabel: "Livestream") { deck in
                for index in deck.slides.indices {
                    if let lowerThird = made.existingLowerThirds[deck.slides[index].id] {
                        deck.slides[index].streamDesign = .lowerThirdImage(lowerThird)
                    }
                }
            }
            for (slideID, lowerThird) in made.existingLowerThirds {
                actionRouter?.noteStreamDesign(.lowerThirdImage(lowerThird), forSlides: [slideID])
            }
        }
        if !made.existingSideTVs.isEmpty {
            model.updateSlides(presentationID: presentationID, undoLabel: "Side TVs Picture") { deck in
                for index in deck.slides.indices {
                    if let side = made.existingSideTVs[deck.slides[index].id] {
                        deck.slides[index].sideTVsMediaId = side
                    }
                }
            }
        }
        let added = made.slides
        guard !added.isEmpty else { return made.changesExisting }
        model.insertSlides(presentationID, slides: added, afterSlideID: afterSlideID)
        let asked = LivestreamPromptRequest.make(model, presentationID: presentationID, added: added) { design, ids in
            let chosen = Set(ids)
            model.updateSlides(presentationID: presentationID, undoLabel: "Livestream") { deck in
                for index in deck.slides.indices where chosen.contains(deck.slides[index].id) {
                    deck.slides[index].streamDesign = design
                }
            }
            actionRouter?.noteStreamDesign(design, forSlides: chosen)
        }
        if let asked { livestreamPrompt = livestreamPrompt.map { $0.adding(asked) } ?? asked }
        return true
    }

    private func cardHeader(
        _ item: ServiceItem,
        @ViewBuilder detail: () -> some View,
        @ViewBuilder leading: () -> some View = { EmptyView() },
        @ViewBuilder accessory: () -> some View = { EmptyView() }
    ) -> some View {
        // No card: a hairline above, the name, the item's controls, and the
        // section chips; the page's own background shows through.
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                // The same badge as the item's row in the plan list.
                ItemKindBadge(kind: HopeStyle.kind(
                    of: item, presentation: item.itemKind == .presentation ? model.presentation(item.refId) : nil))
                Text(displayName(item))
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                leading()
                actionsChip(item)
                if let plan = try? model.service(serviceID), let tags = model.stageStreamTags(for: item, in: plan) {
                    // A presentation's tags open what it puts on each screen.
                    if item.itemKind == .presentation, !item.refId.isEmpty, !runOnly {
                        Button { presentationScreens = PresentationScreensTarget(id: item.refId) } label: {
                            StageStreamTagLine(tags: tags)
                        }
                        .buttonStyle(.plain)
                        .help(tags.help + " Click to choose its type, livestream and stage.")
                    } else {
                        StageStreamTagLine(tags: tags)
                    }
                }
                Spacer(minLength: 8)
                detail()
            }

            accessory()
        }
        .padding(.top, 10)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Self.hairline }
        // The item's scroll anchor is the top of its section
        // (StickySection), not this header: stuck, the header sits at the
        // bottom of its section, and a jump up to the item landed there, a
        // grid's height short of its top.
    }

    /// Every item's actions, one bolt per item down the page: hover lists
    /// them, a click opens the Actions panel. Neither selects the item or
    /// sends anything out.
    @ViewBuilder
    private func actionsChip(_ item: ServiceItem) -> some View {
        if PlanItemActions.carriesActions(item) {
            let bolt = PlanItemActionsBolt(
                model: model, item: item, timers: controls?.actionRouter?.timerChoices ?? [],
                editable: !runOnly, chip: true)
            if runOnly {
                bolt
            } else {
                Button {
                    DiagnosticsStore.shared.note("planPage.actionsBolt", detail: "\(item.id) \"\(item.name)\"")
                    actionsTarget = PlanItemActionsTarget(id: item.id)
                } label: {
                    bolt
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func activeArrangementName(
        _ item: ServiceItem, _ presentation: Presentation
    ) -> String? {
        guard let id = item.arrangementId, !id.isEmpty else { return nil }
        return presentation.arrangements?.first { $0.id == id }?.name
    }

    private func jumpToBlock(
        _ item: ServiceItem, _ presentation: Presentation, _ slides: [Slide],
        pill: Int, proxy: ScrollViewProxy
    ) {
        let starts = SlideSceneBuilder.arrangementBlockStarts(
            for: presentation, arrangementId: item.arrangementId
        )
        guard starts.indices.contains(pill), starts[pill] < slides.count else { return }
        let headerFraction = viewportHeight > 0
            ? min(((headerHeights.values[item.id] ?? 44) + 12) / viewportHeight, 0.4) : 0
        withAnimation(.easeOut(duration: 0.2)) {
            proxy.scrollTo(
                SlideGridBody.tileAnchor(contextID: item.id, index: starts[pill]),
                anchor: UnitPoint(x: 0, y: headerFraction)
            )
        }
    }

    @ViewBuilder
    private func arrangementMenu(_ item: ServiceItem, _ presentation: Presentation) -> some View {
        if let arrangements = presentation.arrangements, !arrangements.isEmpty {
            Menu("Arrangement") {
                Toggle("Default", isOn: Binding(
                    get: { item.arrangementId?.isEmpty ?? true },
                    set: { _ in
                        model.setServiceItemArrangement(
                            serviceID, itemID: item.id, arrangementID: nil
                        )
                    }
                ))
                Divider()
                ForEach(arrangements, id: \.id) { arrangement in
                    Toggle(arrangement.name, isOn: Binding(
                        get: { item.arrangementId == arrangement.id },
                        set: { _ in
                            model.setServiceItemArrangement(
                                serviceID, itemID: item.id, arrangementID: arrangement.id
                            )
                        }
                    ))
                }
            }
        }
    }

    private func pointNewSlide(at itemID: String?) {
        if let itemID {
            NewSlideRouter.shared.route = NewSlideRoute(contextID: itemID)
        }
    }

    private func presentationCardBody(
        _ item: ServiceItem, _ presentation: Presentation, _ slides: [Slide]
    ) -> some View {
        let theme = model.theme(presentation.themeId)

        return VStack(alignment: .leading, spacing: 10) {
            SlideGridBody(
                    model: model, render: render, controls: controls,
                    presentation: presentation, theme: theme,
                    slides: slides,
                    arrangementId: item.arrangementId,
                    contextID: item.id,
                    roundedCorners: roundedCorners,
                    hideScopedBackgrounds: hideScopedBackgrounds,
                    legibleText: legibleText,
                    chosenAcross: slidesAcross,
                    deleteRequests: deleteRequests,
                    clipboardRequests: clipboardRequests,
                    pastesAtEndCheck: { [focus, id = item.id] in focus.itemID == id },
                    newSlideContexts: ((try? model.service(serviceID))?.items ?? [])
                        .filter { $0.itemKind == .presentation }.map(\.id),
                    buildsRowsNearView: true,
                    marqueeMargin: 12
                )
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, Self.itemGap)
    }

    @ViewBuilder
    private func mediaQuickMenu(_ item: ServiceItem) -> some View {

        Group {
            if !runOnly {
                MediaCueMenuItems(
                    model: model, actionRouter: controls?.actionRouter,
                    mediaID: item.refId, state: mediaMenuState,
                    fallbackName: item.name
                )
            }
        }
    }

    private func mediaCardBody(_ item: ServiceItem) -> some View {
        let media = model.media(item.refId)
        let isLive = controls?.isMediaLive(item.refId) ?? false
        let tileShape = RoundedRectangle.standard(
            roundedCorners ? CornerStandard.element : 0
        )

        let across = SlidesAcross.resolved(
            slidesAcross, width: pageWidth - Self.pageMargin * 2, spacing: SlideGridMetrics.spacing)
        let row = SlidesAcross.rows(count: 1, across: across)[0]
        let radius = roundedCorners ? CornerStandard.element : 0
        return HStack(alignment: .top, spacing: SlideGridMetrics.spacing) {
            VStack(alignment: .leading, spacing: SlideGridMetrics.labelGap) {
            PosterImage(model: model, mediaId: item.refId)
                .aspectRatio(16 / 9, contentMode: .fit)
                .background(Color.black.opacity(0.35))
                .clipShape(tileShape)
                // Live as on the slide tiles: a red ring just outside, and the tag.
                .overlay {
                    if isLive {
                        RoundedRectangle(cornerRadius: radius + 3, style: .continuous)
                            .strokeBorder(HopeStyle.live, lineWidth: 3)
                            .padding(-3)
                    } else {
                        tileShape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if isLive {
                        Text("LIVE")
                            .font(.system(size: 9, weight: .heavy))
                            .tracking(0.6)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(HopeStyle.live, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                            .padding(5)
                    }
                }

                .overlay {
                    if !isLive {
                        Image(systemName: "play.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(12)
                            .background(.black.opacity(0.45), in: Circle())
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {

                    if let media { controls?.fire(mediaItem: media, context: .serviceItem(id: item.id)) }
                }

                .contextMenu { mediaQuickMenu(item) }
                // A countdown takes a video dropped from the media bin or the Finder.
                .onDrop(of: [.plainText, .fileURL], delegate: countdownDrop(item))
                .overlay { countdownDropRing(item, shape: tileShape) }

                .id("mediaTileMenu|\(item.id)|\(media == nil)")
                // Named like a slide tile: the countdown with its length,
                // anything else by its name.
                TileCaption(label: mediaLabel(item, media))
            }
            .frame(maxWidth: .infinity)
            ForEach(0 ..< row.fillers, id: \.self) { _ in
                Color.clear.frame(height: 0).frame(maxWidth: .infinity)
            }
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, Self.itemGap)
    }

    @ViewBuilder
    private func mediaContext(_ media: MediaItem) -> some View {
        HStack(spacing: 4) {
            if model.isMediaFileMissing(media) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .help("\u{201C}\(media.fileName)\u{201D} isn't on this Mac")
            }
            if media.inPoint != nil || media.outPoint != nil {
                Image(systemName: "scissors")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .help("Trimmed")
            }
            if media.playsLooping {
                Image(systemName: "repeat")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .help("Loops")
            }
            if let label = durationLabel(media) {
                Text(label)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func mediaLabel(_ item: ServiceItem, _ media: MediaItem?) -> SlideLabel {
        SlideLabels.mediaItem(
            name: media?.name ?? item.name, isCountdown: item.isCountdown == true,
            durationSeconds: media.flatMap(playedSeconds))
    }

    /// A video's length as it plays: trimmed to its in and out points.
    private func playedSeconds(_ media: MediaItem) -> Double? {
        guard media.mediaKind == .video, let total = media.durationSeconds else { return nil }
        return max(0, (media.outPoint ?? total) - (media.inPoint ?? 0))
    }

    private func durationLabel(_ media: MediaItem) -> String? {
        guard let effective = playedSeconds(media) else { return nil }
        let seconds = Int(effective.rounded())
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func displayName(_ item: ServiceItem) -> String {
        model.entry(item.refId)?.name ?? item.name
    }

    private func headerTint(_ item: ServiceItem) -> Color? {
        item.colorHex.flatMap(ColorHex.color).map {
            Color(red: $0.red, green: $0.green, blue: $0.blue, opacity: $0.alpha)
        }
    }

    private func presentRows(_ service: Service) -> [ServiceItem] {
        ServiceRunOrder.ordered(
            service.items.filter { $0.applies(toTime: nil) && (!$0.isHidden || $0.itemKind == .header) },
            by: nil)
    }

    private func firePositions(_ service: Service) -> [FirePosition] {
        var positions: [FirePosition] = []
        for item in model.runOfShow(service) where item.itemKind == .presentation {

            guard let presentation = model.presentation(item.refId) else { continue }
            let slides = model.arrangedSlides(presentation, arrangementId: item.arrangementId)
            for (index, slide) in slides.enumerated() {
                positions.append(FirePosition(
                    itemID: item.id, presentation: presentation,
                    arrangementId: item.arrangementId,
                    occurrence: index, slide: slide
                ))
            }
        }
        return positions
    }

    /// `order` is the plan's item ids in run order, media items included,
    /// so a press made while a plan video is up goes to the item after it.
    private func fireStep(_ delta: Int, _ positions: [FirePosition], order: [String]) {
        guard let controls, !positions.isEmpty else { return }

        let settled = delta > 0 && NSEvent.modifierFlags.contains(.option)
        controls.advance(steps: delta, settled: settled) {
            // Empty presentations have no places, so a step skips them.
            let places = positions.map { PlanSlideSteps.Place(itemID: $0.itemID, occurrence: $0.occurrence) }
            guard let next = PlanSlideSteps.step(
                delta, from: controls.planStepStart(order: order), order: order, in: places)
            else { return }
            let position = positions[next]
            controls.fire(
                slide: position.slide, in: position.presentation,
                arrangementId: position.arrangementId,
                contextID: position.itemID, occurrence: position.occurrence
            )
        }
    }
}

private struct PillDropDelegate: DropDelegate {
    let index: Int
    let width: () -> CGFloat
    let setDropIndex: (Int?) -> Void

    let perform: (Int, String) -> Bool

    private func target(for info: DropInfo) -> Int {
        info.location.x < width() / 2 ? index : index + 1
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        setDropIndex(target(for: info))
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        setDropIndex(nil)
    }

    func performDrop(info: DropInfo) -> Bool {
        let insertBefore = target(for: info)
        setDropIndex(nil)
        guard let provider = info.itemProviders(for: [.plainText, .text]).first
        else { return false }
        _ = provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let payload = object as? String else { return }
            Task { @MainActor in
                _ = perform(insertBefore, String(payload))
            }
        }
        return true
    }
}

extension ServiceContinuousPage {

    /// The countdown takes a video from the media bin (its id) or from the
    /// Finder (imported into Media › Countdowns first). Locked in run-only.
    func countdownDrop(_ item: ServiceItem) -> PayloadDropDelegate {
        PayloadDropDelegate(
            enabled: !runOnly && item.isCountdown == true,
            accepts: { payload in
                payload.files.isEmpty
                    ? model.isCountdownVideoDrop(payload.text, on: item)
                    : model.isCountdownVideoFileDrop(payload.files, on: item)
            },
            targeted: { on in
                if on { countdownDropItemID = item.id } else if countdownDropItemID == item.id { countdownDropItemID = nil }
            },
            performText: { !runOnly && model.dropCountdownVideo($0, on: item, planID: serviceID) },
            performFiles: { !runOnly && model.dropCountdownVideoFile($0, on: item, planID: serviceID) }
        )
    }

    @ViewBuilder
    func countdownDropRing(_ item: ServiceItem, shape: some InsettableShape) -> some View {
        if countdownDropItemID == item.id {
            shape.strokeBorder(Color(nsColor: .controlAccentColor).opacity(0.9), lineWidth: 2)
        }
    }

    func unlinkedCard(_ item: ServiceItem) -> some View {
        HStack(spacing: 8) {
            ItemKindBadge(kind: HopeStyle.kind(of: item, presentation: nil))
            Text(item.name)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
            Spacer(minLength: 8)
            if item.refId.isEmpty, item.mxuSongTitle != nil {
                GetLyricsButton(model: model, serviceID: serviceID, item: item)
            }
            if item.isCountdown == true, !runOnly {
                CountdownVideoMenu(model: model, planID: serviceID, item: item)
                    .fixedSize()
            }
            if let duration = item.duration, duration > 0 {
                Text(Duration.seconds(duration).formatted(.time(pattern: .minuteSecond)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Text("Not Linked")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.08), in: Capsule())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle.standard(CornerStandard.element))
        .overlay(
            RoundedRectangle.standard(CornerStandard.element)
                .strokeBorder(Color.primary.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        )
        .contentShape(Rectangle())
        .contextMenu {
            if !runOnly { SongLyricsMenuItems(model: model, serviceID: serviceID, item: item) }
        }
        // A countdown from Shepherd takes a video dropped from the media bin
        // or the Finder.
        .onDrop(of: [.plainText, .fileURL], delegate: countdownDrop(item))
        .overlay { countdownDropRing(item, shape: RoundedRectangle.standard(CornerStandard.element)) }

        .padding(.bottom, 12)

        .id(Self.anchor(unlinked: item.id))
    }

    private func stickySection<Body: View, Header: View>(
        _ item: ServiceItem,
        @ViewBuilder body: () -> Body,
        @ViewBuilder header: () -> Header
    ) -> some View {
        StickySection(
            itemID: item.id, itemName: item.name, margin: Self.pageMargin, heights: headerHeights,
            content: body(), header: header())
    }

    static func anchor(unlinked itemID: String) -> String { "unlinked|" + itemID }

    static func anchor(for itemID: String, in service: Service) -> String {
        service.items.contains { $0.id == itemID && $0.itemKind == .info }
            ? anchor(unlinked: itemID) : itemID
    }

    private func scrollToFocus(
        _ itemID: String?, reason: String, proxy: ScrollViewProxy, service: Service
    ) {
        if let target = focusScroll.request(itemID) {
            DiagnosticsStore.shared.note("present.focus", detail: "scroll \(target) (\(reason))")
            InputTrailRecorder.shared.noteFocusScroll()
            let glides = reason != "appear" && jump != nil
            // Before the page moves: the grids build for where it lands.
            if glides { PresentCardFrames.shared.beginGlide(to: target, duration: Self.jumpSeconds) }
            withAnimation(glides ? jump : nil) {
                pageScroll.position.scrollTo(id: Self.anchor(for: target, in: service), anchor: .top)
            }
            PresentCardFrames.shared.holdCard(target)
            PresentCardFrames.shared.reportLanding(target: target, rows: presentRows(service))
        } else if let itemID {
            DiagnosticsStore.shared.note("present.focus", detail: "hold \(itemID) (\(reason), already there)")
        }
    }

    /// A plan-list click glides to its item; landing on the page doesn't.
    private var jump: Animation? {
        reduceMotion ? nil : .easeInOut(duration: Self.jumpSeconds)
    }

    static let jumpSeconds: TimeInterval = 0.3

    private func revealLive(_ service: Service, cause: String = "keyboard", centers: Bool = true) {
        if let itemID = controls?.liveContextID, let occurrence = controls?.liveOccurrence,
           presentRows(service).contains(where: { $0.id == itemID }) {
            PresentCardFrames.shared.reveal(
                itemID, slide: occurrence, headerHeight: headerHeights.values[itemID] ?? 44,
                cause: cause, centers: centers)
        }
    }

    /// A slide went live some way other than an arrow key here. The page
    /// keeps it in view and the plan list highlights its item, except for a
    /// few seconds after the operator scrolls the page somewhere else. A
    /// clicked slide is already in view and stays under the pointer; the
    /// page only moves enough to show the slide after it, so clicking
    /// through a song brings up its next row. More slides of an item the
    /// operator picked away from never get here.
    private func followLive(_ itemID: String, _ service: Service) {
        guard presentRows(service).contains(where: { $0.id == itemID }) else { return }
        let recorder = InputTrailRecorder.shared
        let scroll = recorder.sincePageScroll(), key = recorder.sinceKey(), click = recorder.sinceClick()
        if PresentFollowRule.selectsLive(sinceScroll: scroll, sinceKey: key, sinceClick: click) {
            onShowItem?(itemID)
        }
        if PresentFollowRule.reveals(sinceScroll: scroll, sinceKey: key, sinceClick: click) {
            revealLive(service, cause: "live")
        } else if (click ?? .infinity) <= PresentFollowRule.clickWindow {
            revealLive(service, cause: "click", centers: false)
        }
    }
}

/// The page's selection box, read here so a drag re-renders this and not
/// the page.
private struct PageMarqueeBox: View {
    let marquee: PageMarquee

    var body: some View {
        if let rect = marquee.rect {
            PageMarquee.box(rect)
        }
    }
}

/// The operator's picks in the plan list, counted so picking the same item
/// twice still registers. A reference the page holds but never reads in its
/// body: as the page's own state, each pick re-ran the page and every grid
/// on it. Only LiveSlideFollow reads it.
@MainActor @Observable
private final class PresentPicks {
    private(set) var itemID: String?
    private(set) var count = 0

    func pick(_ itemID: String?) {
        self.itemID = itemID
        count += 1
    }
}

/// Where a plan-list pick moves the page, in an object of its own: held as
/// the page's state, setting it re-ran the page's body (and every grid).
@MainActor @Observable
final class PlanPageScroll {
    var position = ScrollPosition()
}

/// Binds the page's scroll view to `PlanPageScroll`, reading the position
/// here rather than in the page's content.
private struct PlanPageScrollPosition: ViewModifier {
    let pageScroll: PlanPageScroll

    func body(content: Content) -> some View {
        @Bindable var scroll = pageScroll
        content.scrollPosition($scroll.position)
    }
}

/// Clicking the item already selected in the plan list scrolls back to it.
/// The shell counts those clicks; this reads the count so the page doesn't.
private struct PlanPageReselectFollow: View {
    @Binding var focusScroll: PresentFocusScroll
    let onReselect: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: focusScroll.reselects) { _, _ in onReselect() }
    }
}

/// Watches what's live for ServiceContinuousView, so a fire re-renders this
/// and not the page (see slideGridHostsNeverReadTheLiveSlide). An item the
/// operator picked away from is let go until another goes live
/// (PresentLiveHold), so a looping slideshow doesn't pull them back.
private struct LiveSlideFollow: View {
    let controls: ServiceControls?
    let picks: PresentPicks
    let follow: (String) -> Void

    @State private var hold = PresentLiveHold()

    var body: some View {
        Color.clear
            .onChange(of: picks.count) { _, _ in
                hold.selected(picks.itemID, live: controls?.liveContextID)
            }
            .onChange(of: place) { _, _ in
                if let itemID = controls?.liveContextID, hold.follows(live: itemID) { follow(itemID) }
            }
    }

    private var place: String? {
        controls?.liveContextID.map { "\($0)#\(controls?.liveOccurrence ?? -1)" }
    }
}

extension ServiceItem {

    var presentRowIdentity: String { id + "|" + itemKind.rawValue }
}

private struct CardRefresh<Content: View>: View {
    let model: AppModel
    @ViewBuilder var content: () -> Content

    var body: some View {
        let _ = model.listVersion
        content()
    }
}

struct WrapLayout: Layout {
    var spacing: CGFloat = 4
    var lineSpacing: CGFloat = 4

    func sizeThatFits(
        proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, maxX: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            x += size.width
            maxX = max(maxX, x)
            x += spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(
            width: width.isFinite ? width : maxX,
            height: subviews.isEmpty ? 0 : y + lineHeight
        )
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        var x = bounds.minX, y = bounds.minY, lineHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

struct ArrangementStrip: View {
    let model: AppModel
    let presentation: Presentation

    /// Where this song's slides fire, so the chip of the section on screen
    /// can light up.
    let controls: ServiceControls?
    let contextID: String?

    @Binding var selection: String?

    var showsPicker = true

    /// The plan item whose order this is, for Edit Order….
    var planItem: (serviceID: String, itemID: String)?

    var onJump: ((Int) -> Void)?

    @Environment(\.runOnly) private var runOnly

    @State private var dropIndex: Int?
    @State private var editingOrder = false

    @State private var pillWidths: [Int: CGFloat] = [:]

    private var sections: [PresentationSection] { presentation.sections ?? [] }
    private var arrangements: [Arrangement] { presentation.arrangements ?? [] }

    private var activeArrangement: Arrangement? {
        guard let id = selection, !id.isEmpty else { return nil }
        return arrangements.first { $0.id == id }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if showsPicker {
                ArrangementPicker(model: model, presentation: presentation, selection: $selection)
            }

            WrapLayout(spacing: 0, lineSpacing: 0) {
                if let order = editableOrder {
                    orderPills(order)
                    if !runOnly {
                        addBlockMenu(order)
                            .padding(PillSize.gap / 2)
                    }
                } else {
                    baseOrderPills
                }
                if !runOnly {
                    Button { editingOrder = true } label: {
                        Label("Edit Order", systemImage: "list.bullet.indent")
                            .font(.system(size: 13, weight: .medium))
                            .labelStyle(.titleAndIcon)
                            .padding(.horizontal, 8)
                            .frame(height: PillSize.height)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .padding(PillSize.gap / 2)
                    .help("Drag the song's sections into the order it's sung in")
                }
            }
            // Each pill carries half a gap around it.
            .padding(.bottom, 2)
            .padding(.leading, 1)
        }
        .sheet(isPresented: $editingOrder) {
            SongOrderSheet(model: model, presentationID: presentation.id, planItem: planItem,
                           arrangementID: selection)
        }
    }

    /// The order the pills show and change.
    private struct Order {
        /// Nil while the song plays its plain slide order ("Default"). The
        /// first change makes an arrangement of it, so the pills work the
        /// same either way.
        let arrangement: Arrangement?
        let sectionIds: [String]
    }

    private var editableOrder: Order? {
        if let arrangement = activeArrangement {
            return Order(arrangement: arrangement, sectionIds: arrangement.sectionIds)
        }
        return SongOrderEdit.editableBaseOrder(of: presentation).map { Order(arrangement: nil, sectionIds: $0) }
    }

    /// For a song whose slide order can't be made into an arrangement as it
    /// is (slides in no section, or one section in two places): to look at
    /// and jump with.
    @ViewBuilder
    private var baseOrderPills: some View {
        let blocks = SlideSceneBuilder.arrangementBlocks(for: presentation)
        let runs = blocks.compactMap { block in
            sections.first { $0.id == presentation.slides[block.lowerBound].sectionId }
        }
        ForEach(Array(runs.enumerated()), id: \.offset) { index, section in
            pill(section.name, section: section, prominent: false, removable: false, slides: blocks[index])
                .contentShape(Capsule())
                .onTapGesture { onJump?(index) }
                .padding(PillSize.gap / 2)
        }
        if runs.isEmpty {
            Text("No sections")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder
    private func orderPills(_ order: Order) -> some View {
        let count = order.sectionIds.count
        let blocks = SlideSceneBuilder.arrangementBlocks(for: presentation, arrangementId: order.arrangement?.id)
        ForEach(Array(order.sectionIds.enumerated()), id: \.offset) { index, sectionId in
            pill(
                sectionName(sectionId),
                section: sections.first { $0.id == sectionId },
                prominent: order.arrangement != nil,
                removable: !runOnly && count > 1,
                slides: blocks[index]
            )

                .opacity(sectionIsEmpty(sectionId) ? 0.45 : 1)
                .help(
                    sectionIsEmpty(sectionId)
                        ? "\(sectionName(sectionId)) has no slides yet"
                        : runOnly ? "Click to go to it"
                        : "Click to go to it. Drag to move it, or click × to take it out."
                )
                .contentShape(Capsule())
                .onTapGesture { onJump?(index) }
                .draggablePayload(runOnly ? nil : "arrblock::\(presentation.id)::\(index)")
                .overlay(alignment: .trailing) {
                    // Always there, in room the pill keeps for it: one that
                    // only came up under the pointer had to be hunted for.
                    // The last one stays: an order with nothing in it plays
                    // every slide.
                    if !runOnly, count > 1 {
                        RemoveSectionButton(controls: controls, contextID: contextID, slides: blocks[index]) {
                            removeBlock(index, from: order)
                        }
                    }
                }
                .contextMenu {
                    if !runOnly {
                        Button("Sing Again Right After") {
                            change(order, "Sing Again") { SongOrderEdit.duplicating(at: index, in: $0) }
                        }
                        Button("Remove Section") { removeBlock(index, from: order) }
                            .disabled(count < 2)
                    }
                }
                // The gaps are part of the drop target, so a pill let go
                // between two others lands there.
                .padding(PillSize.gap / 2)
                .overlay(
                    GeometryReader { geo in
                        Color.clear
                            .onAppear { pillWidths[index] = geo.size.width }
                            .onChange(of: geo.size.width) { _, width in
                                pillWidths[index] = width
                            }
                    }
                    .allowsHitTesting(false)
                )
                .overlay(alignment: .leading) {
                    if dropIndex == index { insertionBar.offset(x: -PillSize.bar / 2) }
                }
                .overlay(alignment: .trailing) {

                    if index == count - 1, dropIndex == count {
                        insertionBar.offset(x: PillSize.bar / 2)
                    }
                }
                .onDrop(of: [.plainText, .text], delegate: PillDropDelegate(
                    index: index,
                    width: { pillWidths[index] ?? 90 },
                    setDropIndex: { dropIndex = $0 },
                    perform: { insertBefore, payload in
                        guard !runOnly else { return false }
                        let applied = dropBlock(
                            payload, order: order, before: insertBefore
                        )

                        dropIndex = nil
                        return applied
                    }
                ))
        }
    }

    /// Takes one block out of the order. Not the one on the screens: its
    /// slide would lose its place, and the next press would skip one.
    private func removeBlock(_ index: Int, from order: Order) {
        let blocks = SlideSceneBuilder.arrangementBlocks(for: presentation, arrangementId: order.arrangement?.id)
        if let controls, blocks.indices.contains(index),
           controls.isLive(contextID: contextID, places: blocks[index]) {
            NSSound.beep()
            return
        }
        change(order, "Remove Section") { SongOrderEdit.removing(at: index, in: $0) }
    }

    /// Changes the order, undoable with ⌘Z.
    private func change(_ order: Order, _ label: String, _ edit: ([String]) -> [String]) {
        let before = order.sectionIds
        let after = edit(before)
        guard after != before else { return }
        guard let arrangement = order.arrangement else {
            model.startSongOrder(after, for: presentation, label: label) { [$selection] in $selection.wrappedValue = $0 }
            return
        }
        let presentationID = presentation.id
        let model = model
        let write = { (order: [String]) -> Bool in
            model.updateArrangement(presentationID, arrangementID: arrangement.id) { $0.sectionIds = order }
            return true
        }
        _ = write(after)
        model.moveUndo.registerMove(label: label, undo: { write(before) }, redo: { write(after) })
    }

    private var insertionBar: some View {
        Capsule()
            .fill(Color.accentColor)
            .frame(width: PillSize.bar, height: PillSize.height)
    }

    private func sectionIsEmpty(_ sectionId: String) -> Bool {
        !presentation.slides.contains { $0.sectionId == sectionId }
    }

    private func addBlockMenu(_ order: Order) -> some View {
        Menu {
            ForEach(sections) { section in
                let slideCount = presentation.slides.count { $0.sectionId == section.id }
                Button(
                    "\(section.name)  —  \(slideCount == 1 ? "1 slide" : "\(slideCount) slides")"
                ) {
                    change(order, "Add Section") { SongOrderEdit.inserting(section.id, before: nil, in: $0) }
                }
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: PillSize.height, height: PillSize.height)
                .background(Color.primary.opacity(0.07), in: Circle())
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Add a section")
    }

    private func dropBlock(
        _ payload: String, order: Order, before targetIndex: Int
    ) -> Bool {
        let parts = payload.components(separatedBy: "::")
        guard parts.count == 3, parts[0] == "arrblock", parts[1] == presentation.id,
              let from = Int(parts[2]), order.sectionIds.indices.contains(from)
        else { return false }
        guard SongOrderEdit.moving(from: from, before: targetIndex, in: order.sectionIds)
            != order.sectionIds else { return false }
        change(order, "Move Section") { SongOrderEdit.moving(from: from, before: targetIndex, in: $0) }
        return true
    }

    private func sectionName(_ id: String) -> String {
        sections.first { $0.id == id }?.name ?? "Deleted Section"
    }

    private func pill(
        _ name: String, section: PresentationSection?, prominent: Bool, removable: Bool, slides: Range<Int>
    ) -> some View {
        SectionPill(
            name: name,
            fill: section?.resolvedColorHex(paletteColors: model.groupColors).flatMap(GroupColor.color),
            prominent: prominent, removable: removable,
            controls: controls, contextID: contextID, slides: slides
        )
    }
}

/// The song order's pills, on the page and in Edit Order: big enough to read, grab and take out from the
/// booth without aiming.
enum PillSize {
    static let height: CGFloat = 30
    /// Between pills and between rows of them, half on each pill; the
    /// insertion bar sits in it.
    static let gap: CGFloat = 8
    static let bar: CGFloat = 3
    /// The × and its room at a pill's end.
    static let remove: CGFloat = 30
}

/// One section of the order. Filled in the live color while one of its
/// slides is on the screens.
private struct SectionPill: View {
    let name: String
    let fill: Color?
    let prominent: Bool
    /// Keeps room at the end for the ×, on the section on the screens too
    /// (which has none), so nothing shifts as the song moves along.
    let removable: Bool
    let controls: ServiceControls?
    let contextID: String?
    /// Its slides, as places in the order: a chorus sung three times has
    /// three chips, and only the one being sung lights up.
    let slides: Range<Int>

    var body: some View {
        let isLive = controls?.isLive(contextID: contextID, places: slides) == true
        // Outlined in the group's color, not filled: the tiles already carry
        // the colors, and the one filled chip is where the song is. The text
        // keeps its weight, so nothing shifts as the light moves along.
        Text(name)
            .font(.system(size: 14, weight: .medium))
            .lineLimit(1)
            .foregroundStyle(isLive ? Color.white : Color.primary.opacity(prominent ? 1 : 0.8))
            .padding(.leading, 13)
            .padding(.trailing, removable ? PillSize.remove : 13)
            .frame(height: PillSize.height)
            .background(
                isLive ? HopeStyle.live
                    : fill.map { $0.opacity(prominent ? 0.22 : 0.10) }
                    ?? Color.primary.opacity(prominent ? 0.08 : 0.04),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    isLive ? HopeStyle.live
                        : (fill ?? Color.primary.opacity(0.35)).opacity(prominent ? 0.9 : 0.6),
                    lineWidth: 1
                )
            )
            .accessibilityLabel(isLive ? "Live, \(name)" : name)
    }
}

/// The × on a section of the order. The section on the screens has
/// none: it can come out once the song has moved on.
private struct RemoveSectionButton: View {
    let controls: ServiceControls?
    let contextID: String?
    let slides: Range<Int>
    let remove: () -> Void

    @State private var hovered = false

    var body: some View {
        if controls?.isLive(contextID: contextID, places: slides) != true {
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white.opacity(hovered ? 1 : 0.85), hovered ? Color.red : Color(white: 0.5).opacity(0.55))
                    .frame(width: PillSize.remove, height: PillSize.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .accessibilityLabel("Take this section out of the order")
            .help("Take this out of the order (⌘Z undoes)")
        }
    }
}

struct ArrangementPicker: View {
    let model: AppModel
    let presentation: Presentation
    @Binding var selection: String?

    @State private var renamingArrangement = false
    @State private var renameText = ""
    @Environment(\.runOnly) private var runOnly

    private var arrangements: [Arrangement] { presentation.arrangements ?? [] }

    private var activeArrangement: Arrangement? {
        guard let id = selection, !id.isEmpty else { return nil }
        return arrangements.first { $0.id == id }
    }

    private var chipTitle: String {
        let name = activeArrangement?.name ?? "Default"
        return name.count > 12 ? String(name.prefix(12)) + "…" : name
    }

    var body: some View {
        if runOnly {
            Text(chipTitle)
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            pickerMenu
        }
    }

    private var pickerMenu: some View {
        Menu {

            Toggle("Default", isOn: Binding(
                get: { selection?.isEmpty ?? true },
                set: { _ in selection = nil }
            ))
            if !arrangements.isEmpty {
                Divider()
                ForEach(arrangements, id: \.id) { arrangement in
                    Toggle(arrangement.name, isOn: Binding(
                        get: { selection == arrangement.id },
                        set: { _ in selection = arrangement.id }
                    ))
                }
            }
            Divider()
            Button("New Arrangement") {

                model.addArrangement(presentation.id) { created in
                    selection = created.id
                }
            }
            Button(activeArrangement.map { "Duplicate \u{201C}\($0.name)\u{201D}" } ?? "Duplicate Default") {
                model.duplicateArrangement(presentation.id, arrangementID: activeArrangement?.id) { copy in
                    selection = copy.id
                }
            }
            if let arrangement = activeArrangement {
                Button("Rename\u{2026}") {
                    renameText = arrangement.name
                    renamingArrangement = true
                }
                Button("Delete \u{201C}\(arrangement.name)\u{201D}", role: .destructive) {
                    selection = nil
                    model.deleteArrangement(presentation.id, arrangementID: arrangement.id)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "list.number")
                    .font(.system(size: 9, weight: .semibold))
                Text(chipTitle)
                    .font(.caption.weight(.medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .semibold))
            }
            .foregroundStyle(activeArrangement == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Which arrangement plays here")
        .alert("Rename Arrangement", isPresented: $renamingArrangement) {
            TextField("Name", text: $renameText)
            Button("Rename") {
                let trimmed = renameText.trimmingCharacters(in: .whitespaces)
                if let arrangement = activeArrangement, !trimmed.isEmpty {
                    model.updateArrangement(
                        presentation.id, arrangementID: arrangement.id
                    ) { $0.name = trimmed }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

private struct CardSlidePosition: View {
    let controls: ServiceControls?
    let itemID: String
    let slideCount: Int

    var body: some View {
        Text(detail)
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
    }

    private var detail: String {
        if controls?.liveContextID == itemID, let occurrence = controls?.liveOccurrence {
            "Slide \(occurrence + 1) of \(slideCount)"
        } else {
            slideCount == 0 ? "No slides" : slideCount == 1 ? "1 slide" : "\(slideCount) slides"
        }
    }
}

private struct EmptyDeckNewSlide: Identifiable {
    let presentationID: String
    let themeId: String
    let afterSlideID: String?
    var id: String { presentationID }
}

/// Behind an item header only while it is pinned at the top, so tiles
/// scrolling under it don't show through its text. It reaches over the page
/// margins to the edges.
/// An item's header, pinned to the top of the page while its slides scroll
/// under it. Where it sits is worked out from the section's frame as the
/// page moves, and only a header whose place changes is drawn again: the
/// headers of every other item stay put. (It used to be a GeometryReader
/// per item, which re-ran every header on the page each frame of a scroll
/// or a glide to an item.)
private struct StickyHeader<Content: View>: View {
    let headerHeight: CGFloat
    let margin: CGFloat
    @ViewBuilder let content: Content

    /// How far the header is pushed down to stay at the top, and how much
    /// of its section is left below it before the next one takes over.
    @State private var stick: CGFloat = 0
    @State private var room: CGFloat = .infinity

    var body: some View {
        // Stuck, it floats as a glass pill clear of the top and the side
        // panels. As its section runs out it lifts away, and the next item's
        // header snaps into place: the springs run only as those flip, never
        // per scroll frame, and the offset itself is never animated.
        let stuck = stick > 0
        let leaving = stuck && room < Self.handOff
        content
            .padding(.horizontal, stuck ? 14 : 0)
            .padding(.vertical, stuck ? 4 : 0)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            // Only while stuck: glass held at opacity 0 still costs a blur.
            .background { if stuck { StuckHeaderBackdrop(margin: margin) } }
            .padding(.horizontal, stuck ? Self.inset : 0)
            .scaleEffect(leaving ? 0.96 : 1, anchor: .top)
            .opacity(leaving ? 0 : 1)
            .animation(.spring(duration: 0.25), value: leaving)
            .animation(.spring(duration: 0.25), value: stuck)
            .offset(y: stick + (stuck ? Self.gap : 0))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onGeometryChange(for: CGPoint.self) { [headerHeight] proxy in
                let frame = proxy.frame(in: .named(ServiceContinuousView.scrollSpace))
                let limit = proxy.size.height - headerHeight
                let pushed = -frame.minY
                return CGPoint(x: max(0, min(pushed, limit)), y: limit - pushed)
            } action: { value in
                if stick != value.x { stick = value.x }
                // Only crossing the hand-off line matters, so the view isn't
                // rewritten for every point of scroll.
                let near = value.y < Self.handOff
                if near != (room < Self.handOff) { room = value.y }
            }
    }

    static var inset: CGFloat { StuckPill.inset }
    static var gap: CGFloat { StuckPill.gap }
    static var handOff: CGFloat { StuckPill.handOff }
}

/// The stuck header pill's spacing.
private enum StuckPill {
    /// From each side panel, and from the top.
    static let inset: CGFloat = 16
    static let gap: CGFloat = 8
    /// How much of its section is left when the pill lifts for the next.
    static let handOff: CGFloat = 44
}

/// The stuck header's pill: Liquid Glass, a soft shadow, and behind it a
/// fade from the top so slides scrolling under it don't show as a hard
/// edge above it.
private struct StuckHeaderBackdrop: View {
    let margin: CGFloat

    var body: some View {
        Capsule()
            .fill(Color.black.opacity(0.18))
            .glassEffect(.regular, in: Capsule())
            .shadow(color: .black.opacity(0.35), radius: 10, y: 3)
            .background(alignment: .top) {
                LinearGradient(colors: [Color.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 64)
                    .padding(.horizontal, -(margin + StuckPill.inset))
                    .offset(y: -StuckPill.gap - 8)
                    .allowsHitTesting(false)
            }
            .allowsHitTesting(false)
    }
}

/// What on an item's slides needs a look before the service, as one count in
/// its header rather than a triangle on every tile. Clicking it lists them.
private struct PresentationIssuesBadge: View {
    let model: AppModel
    let serviceID: String
    let itemID: String
    let presentation: Presentation
    let arrangementId: String?
    let slides: [Slide]
    /// What plan sync noticed about the item's order: Shepherd's
    /// arrangement names a section this song doesn't have.
    var orderNotes: [String] = []

    @State private var clippedSlideIDs: Set<String> = []
    @State private var listing = false
    @State private var fixing = false
    @State private var fixError: String?
    @Environment(\.runOnly) private var runOnly

    private struct Issue: Identifiable {
        let id: String
        /// "Slide 3", or "Order" for the item's arrangement.
        let place: String
        let text: String
    }

    private struct CheckKey: Equatable {
        let presentation: Presentation
        let arrangementId: String?
        let themes: [Theme?]
    }

    /// Each slide once, numbered where it first plays.
    private var firstPlays: [(number: Int, slide: Slide)] {
        var seen = Set<String>()
        return slides.enumerated().compactMap { index, slide in
            seen.insert(slide.id).inserted ? (index + 1, slide) : nil
        }
    }

    private func theme(for slide: Slide) -> Theme? {
        slide.themeId != nil || slide.unthemed == true
            ? model.theme(for: slide, in: presentation) : model.theme(presentation.themeId)
    }

    private var issues: [Issue] {
        orderNotes.map { Issue(id: "order|" + $0, place: "Order", text: $0) }
        + firstPlays.flatMap { number, slide -> [Issue] in
            var found: [Issue] = []
            let missing = MediaReferences.ids(in: slide).sorted().filter(model.isMediaMissing(mediaID:))
            if !missing.isEmpty {
                let names = missing.compactMap { model.media($0)?.name }
                found.append(Issue(
                    id: slide.id + "|media", place: "Slide \(number)",
                    text: names.isEmpty
                        ? "A media file isn't on this Mac"
                        : "\u{201C}\(names.joined(separator: "\u{201D}, \u{201C}"))\u{201D} isn't on this Mac"))
            }
            if clippedSlideIDs.contains(slide.id) {
                found.append(Issue(
                    id: slide.id + "|text", place: "Slide \(number)",
                    text: "Text doesn't fit its box; the overflow is cut off"))
            }
            return found
        }
    }

    var body: some View {
        let issues = issues
        let plays = firstPlays
        Group {
            if !issues.isEmpty {
                Button { listing.toggle() } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10))
                        Text("\(issues.count)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                    }
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 6)
                    .frame(height: 20)
                    .background(Color.orange.opacity(0.14), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(issues.count == 1 ? "1 thing to check on these slides" : "\(issues.count) things to check on these slides")
                .popover(isPresented: $listing, arrowEdge: .bottom) { list(issues) }
            }
        }
        .task(id: CheckKey(presentation: presentation, arrangementId: arrangementId, themes: plays.map { theme(for: $0.slide) })) {
            let checks = plays.map { ($0.slide, theme(for: $0.slide)) }
            let presentation = presentation
            let clipped = await Task.detached(priority: .utility) {
                Set(checks.filter { slide, theme in
                    !SlideSceneBuilder.clippedTextObjectIDs(
                        for: slide, theme: theme, presentation: presentation
                    ).isEmpty
                }.map(\.0.id))
            }.value
            if clipped != clippedSlideIDs { clippedSlideIDs = clipped }
        }
    }

    private func list(_ issues: [Issue]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(issues.prefix(12)) { issue in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(issue.place)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .frame(width: 58, alignment: .leading)
                    Text(issue.text)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if issues.count > 12 {
                Text("and \(issues.count - 12) more")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Divider()
            Text(orderNotes.isEmpty
                ? "Fix text in Edit. Locate missing media from the Library."
                : "Fix text or add the missing section in Edit. Locate missing media from the Library.")
                .font(.caption)
                .foregroundStyle(.secondary)
            let blankNames = blankFixableNames
            if !blankNames.isEmpty, !runOnly {
                Button(fixing ? "Adding…" : "Add \(Self.joined(blankNames))") { addBlankSections(blankNames) }
                    .disabled(fixing)
                    .help("Adds an empty slide for each, in Shepherd's order, and clears these warnings")
                if let fixError {
                    Text(fixError).font(.caption).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(12)
        .frame(width: 320, alignment: .leading)
    }

    /// The parts Shepherd's arrangement has that are normally wordless
    /// (a vamp, an outro, an ending): an empty slide holds their place.
    private var blankFixableNames: [String] {
        ShepherdArrangementSync.blankFixableNames(
            in: orderNotes.compactMap(ShepherdArrangementSync.missingName(fromWarning:)))
    }

    /// "Vamp", "Vamp and Outro", "Vamp, Outro and Ending".
    private static func joined(_ names: [String]) -> String {
        guard let last = names.last, names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }

    /// Gives the song a blank slide for each, puts it where Shepherd's
    /// arrangement sings it, and drops those warnings from the item (they
    /// otherwise stay until the next sync).
    private func addBlankSections(_ names: [String]) {
        guard !fixing else { return }
        fixing = true
        fixError = nil
        let presentationID = presentation.id
        let serviceID = serviceID, itemID = itemID, arrangementId = arrangementId
        Task {
            let item = (try? model.service(serviceID))?.items.first { $0.id == itemID }
            // Shepherd's order, so the new parts land where it sings them;
            // without it they go on the end of the arrangement.
            var sequence: [String]?
            var tag: String?
            if let songID = item?.mxuSourceSongId, !songID.isEmpty, ShepherdSync.shared.isConfigured,
               let detail = try? await ShepherdSync.shared.client.song(id: songID) {
                let planned = ShepherdSongMatch.arrangement(
                    in: detail, id: item?.mxuSourceArrangementId, name: item?.mxuArrangementName)
                let order = ShepherdSongMatch.playedSequence(of: detail, arrangement: planned)
                sequence = order.isEmpty ? nil : order
                tag = ShepherdArrangementSync.tag(planned)
            }
            let sequenceNow = sequence, tagNow = tag
            defer { fixing = false }
            guard let current = model.presentation(presentationID) else { return }
            let fix = ShepherdArrangementSync.addBlankSections(
                current, missing: names, sequence: sequenceNow, arrangementId: arrangementId, shepherdTag: tagNow)
            guard !fix.resolved.isEmpty else { return }
            do {
                if !fix.added.isEmpty {
                    // Worked out again as the write lands, on the song as it
                    // is then: an edit made meanwhile counts.
                    let task = model.updatePresentation(presentationID) { song in
                        song = ShepherdArrangementSync.addBlankSections(
                            song, missing: names, sequence: sequenceNow, arrangementId: arrangementId,
                            shepherdTag: tagNow).presentation
                    }
                    _ = try await task.value
                }
                let done = Set(fix.resolved.map { ShepherdArrangementSync.warning(missing: $0) })
                model.updateService(serviceID) { service in
                    guard let index = service.items.firstIndex(where: { $0.id == itemID }),
                          service.items[index].refId == presentationID else { return }
                    let left = (service.items[index].mxuArrangementWarnings ?? []).filter { !done.contains($0) }
                    service.items[index].mxuArrangementWarnings = left.isEmpty ? nil : left
                }
            } catch {
                fixError = error.localizedDescription
            }
        }
    }
}

/// On the pre-service item's header: its slides are the one slideshow every
/// plan shows, so adding, removing or moving one here changes every plan.
struct SharedPreServiceBadge: View {
    var body: some View {
        Text("Shared \u{00B7} every plan")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Color.secondary.opacity(0.12), in: Capsule())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
            .help("Every plan shows these same slides. Changes here change every plan.")
    }
}

/// Every card's header height, mirrored for the page's scroll actions; not
/// observed, so a height change re-runs only its own card.
@MainActor final class HeaderHeightBox {
    var values: [String: CGFloat] = [:]
}

/// A card under its sticky header, the body pushed down by the header's
/// own measured height.
private struct StickySection<Content: View, Header: View>: View {
    let itemID: String
    let itemName: String
    let margin: CGFloat
    let heights: HeaderHeightBox
    let content: Content
    let header: Header

    @State private var measured: CGFloat?

    var body: some View {
        let headerHeight = measured ?? heights.values[itemID] ?? 44
        VStack(alignment: .leading, spacing: 0) {
            // Where a pick scrolls to: the section's own top, which the
            // header leaves when it sticks.
            Color.clear.frame(height: headerHeight).id(itemID)
            content
        }
        .overlay(alignment: .topLeading) {
            StickyHeader(headerHeight: headerHeight, margin: margin) {
                header
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        let old = measured ?? height
                        heights.values[itemID] = height
                        if measured != height { measured = height }
                        if abs(height - old) > 300 {
                            DiagnosticsStore.shared.note(
                                "present.header", detail: "\"\(itemName)\" \(Int(old)) → \(Int(height)) pt")
                        }
                    }
            }
        }
    }
}


/// Takes the pointer in place of the page's items while the operator
/// scrolls (PageScrolling): on top of them, it answers a hit-test first, and
/// the wheel goes on from it to the scroll view. At rest it is not there. An
/// `allowsHitTesting` that turned off and on instead drew every slide's text
/// and badges on the page again as each flick started and stopped.
private struct PageScrollShield: NSViewRepresentable {
    func makeNSView(context: Context) -> PageScrollShieldView { PageScrollShieldView() }
    func updateNSView(_ nsView: PageScrollShieldView, context: Context) {}
}

private final class PageScrollShieldView: NSView {
    // As tall as the page, and nothing to draw: no backing store.
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}

    override func hitTest(_ point: NSPoint) -> NSView? {
        PageScrolling.shared.active ? super.hitTest(point) : nil
    }
}
