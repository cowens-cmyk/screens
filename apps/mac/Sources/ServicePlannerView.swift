import AppKit
import PresenterCore
import SlideScene
import SwiftUI
import UniformTypeIdentifiers

struct RunOrderList: View, Equatable {
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var controls: ServiceControls?
    let serviceID: String

    var render: RenderContext?
    /// The plan's current item. Held, not bound: a `@Binding` here re-ran
    /// the whole list whenever the item changed, though the body doesn't
    /// read it (SwiftUI's own change report said so, a click at a time).
    /// `RunOrderCurrentFollow` binds to it and passes changes on.
    let currentItem: RunOrderCurrentItem

    var onReselect: () -> Void = {}
    /// The plan window's kinds of new item (song, message, …); without it
    /// the add menu offers the older generic choices.
    var planAdds: PlanAddActions? = nil

    @Environment(\.runOnly) private var runOnly
    /// The plan panel this list is in, if any. Read only when a click
    /// comes, so the panel opening and folding doesn't redraw the list.
    @Environment(\.shellPanel) private var shellPanel


    @State private var addingHeader = false
    @State private var headerText = ""
    @State private var collapsedHeaders: Set<String> = []

    @State private var showHidden = false

    private var collapseKey: String { "runOrder.collapsed.\(serviceID)" }

    private func loadCollapsed() {
        collapsedHeaders = Set(
            UserDefaults.standard.stringArray(forKey: collapseKey) ?? []
        )
    }

    private func persistCollapsed() {
        UserDefaults.standard.set(Array(collapsedHeaders), forKey: collapseKey)
    }

    @State private var renamingItem: ServiceItem?
    @State private var itemRenameText = ""

    @State private var applyThemeTarget: ApplyThemeTarget?

    /// The list's selection, row frames and drop target. Its own object:
    /// as `@State` read here, each click, each row's frame as the list
    /// scrolled, and each drag over a row re-ran the whole list, every row
    /// and its menus with it. Small views read what they show from it.
    @State private var marks = RunOrderMarks()

    @State private var marqueeRect: CGRect?

    @State private var marqueeBase: Set<String> = []

    @State private var addingFromLibrary = false


    /// Series art dropped on the plan, building a new series for it.
    @State private var seriesArt: SeriesArtDrop?

    @State private var mediaMenuState = MediaCueMenuState()

    /// The plan item whose Actions panel is open from its row's bolt.
    @State private var actionsTarget: ActionsTarget?
    private struct ActionsTarget: Identifiable { let id: String }

    /// The plan shell re-runs on every click (it reads the current item)
    /// and hands over new closures each time, so the list used to re-run
    /// with it, every row and menu. What it shows comes from these and its
    /// own state; the closures read the shell's live state when called, so
    /// one kept from an earlier pass does the same.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.model === b.model && a.controls === b.controls && a.render === b.render
            && a.serviceID == b.serviceID && (a.planAdds == nil) == (b.planAdds == nil)
    }

    /// Each row's frame, for clicks and the marquee (not observed).
    private var rowFrames: [String: CGRect] { marks.frames.frames }

    private var selectedItemID: String? {
        get { currentItem.binding.wrappedValue }
        nonmutating set { currentItem.binding.wrappedValue = newValue }
    }

    private var renamingItemActive: Binding<Bool> {
        Binding(get: { renamingItem != nil }, set: { if !$0 { renamingItem = nil } })
    }

    var body: some View {
        let _ = BodyMeter.tick(.runOrderList)
        if let service = try? model.service(serviceID) {
            let visible = visibleItems(service)
            let order = visible.map(\.id)
            let changed = model.versionChangedItemIDs(serviceID)
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    runOrderList(service: service, visible: visible, order: order, changed: changed)
                        // A plan with nothing in it yet (a new one made by
                        // hand) says how to fill it, one click from the library.
                        .overlay {
                            if !runOnly, !Self.hasContent(visible) {
                                emptyPlanPrompt
                            }
                        }
                        .animation(HopeMotion.ui(reduced: reduceMotion), value: order)
                        // One highlight, the list's own selection hidden:
                        // its fill under the rows, its edge over them, so it
                        // also rings a header's colored band.
                        .background {
                            RunOrderHighlight(layer: .fill, marks: marks, reduceMotion: reduceMotion)
                        }
                        .overlay {
                            RunOrderHighlight(layer: .edge, marks: marks, reduceMotion: reduceMotion)
                        }
                        // The whole-plan page moves the selection as it
                        // scrolls; keep that row in sight.
                        .modifier(RunOrderCurrentFollow(
                            selectedItemID: currentItem.binding, marks: marks,
                            scrollTo: { proxy.scrollTo($0) }, changed: surfaceItemChanged))
                }
                if !runOnly {
                    Divider()
                    addBar
                }
            }
            // An Anthem session file imports its setlist into this plan. A
            // SongSelect or ChordPro file dropped anywhere on the plan
            // (between rows places it; see onInsert). One picture or one
            // ZIP offers to start this plan's new sermon series, and nothing
            // is read until Build Designs: a plan is dropped on for many
            // reasons, and the art would go to Claude.
            .dropDestination(for: URL.self) { urls, _ in
                guard !runOnly else { return false }
                if let session = urls.first(where: AnthemSessionImporter.accepts) {
                    AnthemSessionImporter.shared.open(session, planID: serviceID)
                    return true
                }
                let lyrics = urls.filter { LyricsFetcher.lyricExtensions.contains($0.pathExtension.lowercased()) }
                if lyrics.isEmpty, PhotoSeries.acceptsOnPlan(urls) {
                    seriesArt = SeriesArtDrop(files: urls)
                    return true
                }
                guard !lyrics.isEmpty else { return false }
                for url in lyrics {
                    LyricsFetcher.shared.importDropped(url, planID: serviceID, beforeItemID: nil, model: model)
                }
                return true
            }
            .sheet(item: $seriesArt) { drop in
                SermonSeriesSheet(model: model, dropped: drop.files, confirmFirst: true) { id in
                    model.useSeries(id, forPlan: serviceID)
                }
            }
            .onAppear {
                loadCollapsed()
                if let id = selectedItemID { marks.selection = [id] }
            }
            .modifier(RunOrderSelectionFollow(marks: marks) { selectionChanged($0, visible: visible) })
            #if DEBUG || MXU_PERF_HOOKS
            .onReceive(NotificationCenter.default.publisher(for: PerfHooks.pickNext)) { _ in
                let items = visible.filter { $0.itemKind != .header }
                guard !items.isEmpty else { return }
                let at = items.firstIndex { $0.id == selectedItemID }.map { ($0 + 1) % items.count } ?? 0
                DiagnosticsStore.shared.note("perf.pick", detail: "\(items[at].id) \"\(items[at].name)\"")
                marks.selection = [items[at].id]
            }
            #endif
            .alert("Add Header", isPresented: $addingHeader) {
                TextField("Header", text: $headerText)
                Button("Add") {
                    model.addServiceHeader(serviceID, name: headerText)
                    headerText = ""
                }
                Button("Cancel", role: .cancel) { headerText = "" }
            }
            .sheet(item: $applyThemeTarget) { target in
                ApplyThemeSheet(
                    appModel: model, render: render, deckThemeId: model.themeID(of: target.presentationID),
                    scope: "Applies to every slide in \u{201C}\(model.entry(target.presentationID)?.name ?? "this presentation")\u{201D}"
                        + (model.presentationHasSlideThemes(target.presentationID)
                            ? ", slides with a theme of their own too." : ".")
                ) { themeId, design in
                    model.applyTheme(to: target.presentationID, themeID: themeId, design: design)
                }
            }
            .alert("Rename Item", isPresented: renamingItemActive) {
                TextField("Name", text: $itemRenameText)
                Button("Rename") {
                    if let target = renamingItem,
                       let entry = model.indexEntry(target.refId) {
                        model.rename(entry, to: itemRenameText)
                    }
                    renamingItem = nil
                }
                Button("Cancel", role: .cancel) { renamingItem = nil }
            } message: {
                Text("This renames the item in the library too — everywhere it's used.")
            }
            .sheet(isPresented: $addingFromLibrary) {
                LibrarySearchSheet(model: model, serviceID: serviceID)
            }
            .mediaCueSheets(model: model, state: mediaMenuState)
            .sheet(item: $actionsTarget) { target in
                PlanItemActionsSheet(model: model, serviceID: serviceID, itemID: target.id)
            }
        } else {
            ContentUnavailableView("Service not found", systemImage: "calendar.badge.exclamationmark")
        }
    }

    private func runOrderList(
        service: Service, visible: [ServiceItem], order: [String], changed: Set<String>
    ) -> some View {
        let positions = ServiceLighting.positions(in: service, model: model)
        @Bindable var marks = marks
        return List(selection: $marks.selection) {
            ForEach(visible, id: \.id) { item in
                let header = item.itemKind == .header
                // One container whatever the row is: a bare if here made
                // SwiftUI run every row to learn its shape on each update.
                VStack(spacing: 0) {
                    if header {
                        headerRow(item, order: order, service: service)
                    } else {
                        itemRow(
                            item, order: order, changed: changed.contains(item.id),
                            position: positions[item.id], service: service)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
                .transition(header ? .identity : .scale(scale: 0.92, anchor: .top).combined(with: .opacity))
                .tag(item.id)
                .listRowSeparator(.hidden)
                .listRowInsets(Self.rowInsets)
                .listRowBackground(RunOrderRowBackground(
                    itemID: item.id, band: header ? headerColor(item) : nil,
                    live: header ? nil : liveCheck(item), marks: marks))
                .reportingGlobalFrame(id: item.id, into: marks.frames)
                .draggablePayload(runOnly ? nil : "svc::" + item.id)
            }
            .onInsert(of: [.plainText, .text, .fileURL]) { index, providers in
                guard !runOnly else { return }
                let anchorID = visible.indices.contains(index) ? visible[index].id : nil
                let single = providers.count == 1
                for provider in providers {
                    // A SongSelect or ChordPro file from Finder.
                    if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                        _ = provider.loadObject(ofClass: URL.self) { url, _ in
                            guard let url else { return }
                            Task { @MainActor in
                                if AnthemSessionImporter.accepts(url) {
                                    AnthemSessionImporter.shared.open(url, planID: serviceID)
                                } else if LyricsFetcher.lyricExtensions.contains(url.pathExtension.lowercased()) {
                                    LyricsFetcher.shared.importDropped(
                                        url, planID: serviceID, beforeItemID: anchorID, model: model)
                                } else if single, !runOnly, PhotoSeries.acceptsOnPlan([url]) {
                                    // Series art or a ZIP, as on the rest of the plan.
                                    seriesArt = SeriesArtDrop(files: [url])
                                }
                            }
                        }
                        continue
                    }
                    _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                        guard let payload = object as? String else { return }
                        Task { @MainActor in
                            insertPayload(payload, beforeItemID: anchorID)
                        }
                    }
                }
            }
            let hidden = ServiceRunOrder.hidden(service.items)
            if !hidden.isEmpty {
                hiddenGroupRow(count: hidden.count)
                    .listRowSeparator(.hidden)
                    .selectionDisabled()
                if showHidden {
                    ForEach(hidden, id: \.id) { item in
                        hiddenRow(item)
                            .listRowSeparator(.hidden)
                            .selectionDisabled()
                    }
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        // Dense rows, so a whole service fits without scrolling.
        .environment(\.defaultMinListRowHeight, Self.rowHeight)
        .background { NativeSelectionHidden() }

        .onDeleteCommand {
            guard !runOnly, !marks.selection.isEmpty else { return }
            requestRemoval(order.filter(marks.selection.contains))
        }
        .listMarquee(
            active: !runOnly, rowFrames: { [frames = marks.frames] in Array(frames.frames.values) },
            began: marqueeBegan, changed: marqueeChanged, ended: marqueeEnded,
            pressedRow: { rowPressed($0, $1, visible: visible) },
            pressedControl: { boltPressed($0, visible: visible) },
            listening: { [shellPanel] in shellPanel?.panel.showsOpenFace ?? true })
        .inputRegion("run order")
        .overlay { ListMarqueeBand(rect: marqueeRect) }
    }

    private func marqueeBegan(_ modifiers: NSEvent.ModifierFlags) {
        InputTrailRecorder.shared.record("marquee in run order")
        marqueeBase = modifiers.contains(.shift) ? marks.selection : []
        if !modifiers.contains(.shift), !modifiers.contains(.command) {
            marks.selection = []
        }
    }

    private func rowPressed(
        _ point: CGPoint, _ modifiers: NSEvent.ModifierFlags, visible: [ServiceItem]
    ) -> (() -> Void)? {
        let id = rowFrames.first { $0.value.contains(point) }?.key
        let reselect = id.map {
            RunOrderSelection.isReselect(
                pressed: $0, current: selectedItemID, command: modifiers.contains(.command),
                shift: modifiers.contains(.shift), control: modifiers.contains(.control))
        } ?? false
        let cue = headerCueClick(point, modifiers, visible: visible)
        guard let id, cue != nil || reselect else { return nil }
        let name = visible.first { $0.id == id }?.name ?? "-"
        return {
            cue?()
            guard reselect else { return }
            DiagnosticsStore.shared.note(
                "runOrder.click", detail: "\(id) \"\(name)\" already selected: jump back to it")
            onReselect()
        }
    }

    /// A press on a row's Actions bolt opens its panel (when editing is
    /// allowed) and is kept from the list either way, so the row isn't
    /// selected and nothing goes live.
    private func boltPressed(_ point: CGPoint, visible: [ServiceItem]) -> (() -> Void)? {
        guard let id = marks.bolts.frames.first(where: { $0.value.contains(point) })?.key else { return nil }
        let name = visible.first { $0.id == id }?.name ?? "-"
        let open = !runOnly
        return {
            DiagnosticsStore.shared.note(
                "runOrder.actionsBolt", detail: "\(id) \"\(name)\" \(open ? "opens its Actions" : "run-only: shown, not opened")")
            if open { actionsTarget = ActionsTarget(id: id) }
        }
    }

    /// A header clicked while presenting sets the lights for its section
    /// (Baptism, Communion…) before anything in it goes up. Only here, on a
    /// real click: selection moved by the arrow keys or restored when the
    /// plan appears must not send a cue. The chevron at the header's leading
    /// edge only folds it.
    private func headerCueClick(
        _ point: CGPoint, _ modifiers: NSEvent.ModifierFlags, visible: [ServiceItem]
    ) -> (() -> Void)? {
        guard let hit = rowFrames.first(where: { $0.value.contains(point) }),
              let header = visible.first(where: { $0.id == hit.key }),
              RunOrderSelection.isHeaderCueClick(
                  pressed: header, presenting: runOnly || HotDefaults.appModeRaw == AppMode.present.rawValue,
                  command: modifiers.contains(.command), shift: modifiers.contains(.shift),
                  control: modifiers.contains(.control), onDisclosure: point.x < hit.value.minX + 20)
        else { return nil }
        return {
            DiagnosticsStore.shared.note("runOrder.headerCue", detail: "\(header.id) \"\(header.name)\"")
            controls?.headerClicked(header.id)
        }
    }

    private func marqueeChanged(_ band: CGRect) {
        marqueeRect = band
        marks.selection = RunOrderSelection.swept(frames: rowFrames, band: band, keeping: marqueeBase)
    }

    private func marqueeEnded() {
        marqueeRect = nil
        marqueeBase = []
    }

    private func selectionChanged(_ selection: Set<String>, visible: [ServiceItem]) {
        let surface = RunOrderSelection.surfaceItem(
            selection: selection, current: selectedItemID, rows: visible)
        if surface != selectedItemID {

            let name = { (id: String?) in id.flatMap { id in visible.first { $0.id == id }?.name } ?? "-" }
            DiagnosticsStore.shared.note(
                "runOrder.surface",
                detail: "\(selectedItemID ?? "-") → \(surface ?? "-") (\(selection.count) selected)"
                    + " \"\(name(selectedItemID))\" → \"\(name(surface))\"; \(InputTrailRecorder.shared.cause())")
            selectedItemID = surface
        }
    }

    private func surfaceItemChanged(_ id: String?) {
        if let id {
            if !marks.selection.contains(id) { marks.selection = [id] }
        } else if !marks.selection.isEmpty {
            marks.selection = []
        }
    }

    private func visibleItems(_ service: Service) -> [ServiceItem] {
        ServiceRunOrder.sidebarRows(service.items, collapsedHeaders: collapsedHeaders, timeHexId: nil, order: nil)
    }

    private func insertPayload(_ payload: String, beforeItemID: String?) {
        // Several tiles from the media bin, as one change.
        if let ids = MediaDrag.group(in: payload) {
            model.addServiceItems(serviceID, refIDs: ids, beforeItemID: beforeItemID)
            return
        }
        // A Prism cue goes on an item, not between them.
        guard PrismScenes.draggedSceneID(payload) == nil else { return }
        let added: ServiceItem? = if !payload.hasPrefix("svc::"), let ref = model.indexEntry(payload),
            let kind: ServiceItemKind = ref.kind == .presentation ? .presentation
                : ref.kind == .media ? .media
                : ref.kind == .audio ? .audio
                : ref.kind == .playlist ? .playlist : nil {
            ServiceItem(id: UUID().uuidString, itemKind: kind, name: ref.name, refId: payload)
        } else {
            nil
        }
        model.updateService(serviceID) { service in
            let insertIndex = beforeItemID.flatMap { id in
                service.items.firstIndex { $0.id == id }
            } ?? service.items.count
            if payload.hasPrefix("svc::") {
                let movingID = String(payload.dropFirst("svc::".count))
                guard let from = service.items.firstIndex(where: { $0.id == movingID })
                else { return }
                let item = service.items.remove(at: from)
                let target = from < insertIndex ? insertIndex - 1 : insertIndex
                service.items.insert(item, at: min(max(target, 0), service.items.count))
            } else if let added {
                service.items.insert(added, at: min(insertIndex, service.items.count))
            }
        }
    }

    private func headerRow(_ item: ServiceItem, order: [String], service: Service) -> some View {
        let collapsed = collapsedHeaders.contains(item.id)
        return HStack(spacing: 6) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) {
                    if collapsed {
                        collapsedHeaders.remove(item.id)
                    } else {
                        collapsedHeaders.insert(item.id)
                    }
                }
                persistCollapsed()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(headerText(item).opacity(0.8))
                    .rotationEffect(.degrees(collapsed ? -90 : 0))
                    .frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(collapsed ? "Expand" : "Collapse")
            // A solid band in the header's color, like ProPresenter's
            // playlist headers.
            Text(item.name)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(headerText(item))
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        // Built when it opens (see RunOrderMenu), not with every row.
        .contextMenu { if !runOnly { RunOrderMenu { headerMenu(item, order: order, service: service) } } }

        .id("runOrderHeaderMenu|\(item.id)|\(inMultiSelection(item.id))|\(item.lightingCue ?? "")")
    }

    /// A header's band: its own color, else a muted Hope navy.
    private func headerColor(_ item: ServiceItem) -> Color {
        item.colorHex.flatMap(ColorHex.color).map {
            Color(red: $0.red, green: $0.green, blue: $0.blue)
        } ?? HopeStyle.navy.opacity(0.85)
    }

    private func headerText(_ item: ServiceItem) -> Color {
        GroupColor.text(onHex: item.colorHex)
    }

    private func inMultiSelection(_ id: String) -> Bool {
        marks.multi.contains(id)
    }

    @ViewBuilder
    private func bulkMenu(_ ids: [String]) -> some View {
        Text("\(ids.count) Items")
        Divider()
        if let service = try? model.service(serviceID) {
            prismCueMenu(ids, service: service)
            Divider()
        }
        Button("Hide") { hide(ids) }
        Button("Remove from Service", role: .destructive) { requestRemoval(ids) }
    }

    /// What a row does with a dragged id: the countdown takes a video, any
    /// item a macro, a presentation a slide from another one.
    private func rowDrop(_ payload: String?, on item: ServiceItem) -> Bool {
        if !runOnly, model.isCountdownVideoDrop(payload, on: item) {
            return model.dropCountdownVideo(payload, on: item, planID: serviceID)
        } else if !runOnly, let comboID = payload.flatMap(comboID(in:)) {
            return addMacro(comboID, to: item)
        } else if !runOnly, let sceneID = PrismScenes.draggedSceneID(payload) {
            return dropPrismScene(sceneID, on: item)
        } else if !runOnly, item.itemKind == .presentation,
           let dragged = payload.flatMap(SlideBulkEdit.draggedSlide(in:)) {
            return model.copySlide(
                dragged.slideID, from: dragged.presentationID,
                to: item.refId, beforeSlideID: nil)
        } else {
            return false
        }
    }

    private func rowAccepts(_ dragged: String?, item: ServiceItem) -> Bool {
        let slideDrag = dragged.flatMap(SlideBulkEdit.draggedSlide(in:))
        return (item.itemKind == .presentation && slideDrag.map { $0.presentationID != item.refId } == true)
            || (!runOnly && dragged.flatMap(comboID(in:)) != nil)
            || (!runOnly && item.itemKind != .header && PrismScenes.draggedSceneID(dragged) != nil)
            || (!runOnly && model.isCountdownVideoDrop(dragged, on: item))
    }

    @ViewBuilder
    private func itemRow(
        _ item: ServiceItem, order: [String], changed: Bool,
        position: ServicePosition? = nil, service: Service? = nil
    ) -> some View {
        HStack(spacing: 8) {
            // An item's color, like a header's, shows as a stripe at its edge.
            if let tint = item.colorHex.flatMap(ColorHex.color) {
                Capsule()
                    .fill(Color(red: tint.red, green: tint.green, blue: tint.blue))
                    .frame(width: 3, height: 16)
            }
            LiveItemKindBadge(
                kind: HopeStyle.kind(
                    of: item, presentation: item.itemKind == .presentation ? model.presentation(item.refId) : nil),
                live: liveCheck(item))

            // The name has the row: everything after it keeps its own size
            // and the name takes the rest. A song's arrangement sits under
            // the name, not beside it. Beside it, and kept whole, it took
            // the room first, and "I Speak Jesus" read "I S…sus" in a panel
            // of the usual width.
            VStack(alignment: .leading, spacing: 0) {
                // Shrinks a little to fit the panel's width before it cuts
                // the name, and never below 10 pt so it reads from the
                // booth chair.
                Text(displayName(item))
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .truncationMode(.middle)
                    .foregroundStyle(item.itemKind == .info ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                if item.itemKind == .presentation, let override = arrangementName(item) {
                    Text(override)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 4)

            // A planned song with no presentation in the library: flag it so
            // it gets imported or linked before Sunday.
            if item.itemKind == .info, item.refId.isEmpty, item.mxuSongTitle != nil {
                getLyricsButton(item)
            }
            if item.isCountdown == true, !runOnly {
                CountdownVideoMenu(model: model, planID: serviceID, item: item)
                    .fixedSize()
            }

            if changed {
                Text("Changed")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .help("Changed in this version. Right-click and choose Use Main's to undo it.")
            }
            AnthemMismatchBadge(model: model, serviceID: serviceID, itemID: item.id)
            if let service, let tags = model.stageStreamTags(for: item, in: service) {
                StageStreamGlyph(tags: tags)
            }
            if PlanItemActions.carriesActions(item) {
                PlanItemActionsBolt(
                    model: model, item: item, timers: controls?.actionRouter?.timerChoices ?? [],
                    editable: !runOnly)
                    .reportingGlobalFrame(id: item.id, into: marks.bolts)
            }
            lightingBadges(item, position: position)
        }
        .overlay(RunOrderDropRing(itemID: item.id, marks: marks))
        .modifier(PlanRowDrop(
            runOnly: runOnly,
            isCountdown: item.isCountdown == true,
            accepts: { rowAccepts($0, item: item) },
            perform: { rowDrop($0, on: item) },
            acceptsFiles: { !runOnly && model.isCountdownVideoFileDrop($0, on: item) },
            performFiles: { !runOnly && model.dropCountdownVideoFile($0, on: item, planID: serviceID) },
            targeted: { over in
                if over {
                    marks.dropTarget = item.id
                } else if marks.dropTarget == item.id {
                    marks.dropTarget = nil
                }
            }
        ))
        .contextMenu {
            if !runOnly {
                RunOrderMenu { itemMenu(item, order: order, changed: changed, position: position, service: service) }
            }
        }

        .id("runOrderRowMenu|\(item.id)|\(item.itemKind.rawValue)|\(item.itemKind == .media && model.media(item.refId) == nil)|\(inMultiSelection(item.id))|\(item.lightingCue ?? "")|\(item.actions?.count ?? 0)|\(item.actions?.first(where: PrismScenes.isPrism)?.prismCueId ?? "")")
    }

    @ViewBuilder
    fileprivate func headerMenu(_ item: ServiceItem, order: [String], service: Service) -> some View {
        let batch = ListMultiSelect.batch(clicked: item.id, selection: marks.multi, order: order)
        if batch.count > 1 {
            bulkMenu(batch)
        } else {
            headerColorMenu(item)
            lightingMenu(item, service: service)
            Divider()

            Button("Hide") { hide([item.id]) }
            removeButton(item)
        }
    }

    @ViewBuilder
    fileprivate func itemMenu(
        _ item: ServiceItem, order: [String], changed: Bool, position: ServicePosition?, service: Service?
    ) -> some View {
        let batch = ListMultiSelect.batch(clicked: item.id, selection: marks.multi, order: order)
        if !runOnly, batch.count > 1 {
            bulkMenu(batch)
        } else if !runOnly {
            SongLyricsMenuItems(model: model, serviceID: serviceID, item: item)

            if let entry = model.entry(item.refId), entry.kind.opensInEditor {
                Button("Edit…") {
                    model.openInEditor(entryID: entry.id)
                    HotDefaults.setAppMode(.edit)
                }
                Divider()
            }
            headerColorMenu(item)
            if let service {
                prismCueMenu([item.id], service: service, position: position)
            }
            if item.actions?.contains(where: { !PrismScenes.isPrism($0) }) == true {
                // The item's own Prism cue isn't a macro: Prism Cue clears it.
                Button("Remove Macros") { setActions(item.actions?.filter(PrismScenes.isPrism), on: item.id) }
            }
            Divider()

            if item.itemKind == .presentation {
                SlideshowMenu(model: model, presentationID: item.refId)
            }
            if item.itemKind == .media {
                // When Video Ends heads this menu for a video.
                MediaCueMenuItems(
                    model: model, actionRouter: controls?.actionRouter,
                    mediaID: item.refId, state: mediaMenuState,
                    fallbackName: item.name
                )
            } else if item.itemKind != .info {

                Button("Rename…") {
                    renamingItem = item
                    itemRenameText = displayName(item)
                }
                if item.itemKind == .presentation {
                    arrangementMenu(item)

                    Button("Apply Theme…") {
                        applyThemeTarget = ApplyThemeTarget(presentationID: item.refId, slideIDs: nil)
                    }
                }
            }
            Divider()
            Button("Hide") { hide([item.id]) }
            if changed {
                Button("Use Main's") { model.useMainForServiceItem(serviceID, itemID: item.id) }
            }
            removeButton(item)
        }
    }

    // MARK: Lighting cues and plan-item macros

    /// The Prism scene the item leaves the lights on, as a pill at the
    /// row's end (PlanCuePill). Its macros count in the row's Actions bolt.
    @ViewBuilder
    private func lightingBadges(_ item: ServiceItem, position: ServicePosition?) -> some View {
        let follows = PrismLink.shared.followsService
        if let cue = ServiceLighting.cue(for: item, position: position, model: model) {
            PlanCuePill(cue: cue, positionName: ServiceLighting.sceneName(for:), follows: follows)
                .layoutPriority(2)
        } else if item.lightingCue == ServicePosition.noneKey {
            Image(systemName: "lightbulb.slash")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .help("No Prism cue for this item")
        }
    }

    /// Right-click › Prism Cue on one item or a selection: Automatic (its
    /// place in the service), any of Prism's scenes, or None.
    @ViewBuilder
    private func prismCueMenu(_ ids: [String], service: Service, position: ServicePosition? = nil) -> some View {
        let items = service.items.filter { ids.contains($0.id) && $0.itemKind != .header }
        let one = items.count == 1 ? items.first : nil
        let chosenScene = one.flatMap { $0.actions?.first(where: PrismScenes.isPrism)?.prismCueId }
        let automatic = one.flatMap { automaticPosition($0, in: service, current: position) }
        if !items.isEmpty {
            Menu("Prism Cue") {
                Toggle(
                    automatic.map { "Automatic (\(ServiceLighting.sceneName(for: $0)))" } ?? "Automatic",
                    isOn: Binding(
                        get: { one != nil && chosenScene == nil && one?.lightingCue == nil },
                        set: { _ in setPrismCue(.automatic, on: items.map(\.id)) }))
                Divider()
                PrismSceneMenuItems(model: model, current: chosenScene ?? one?.lightingCue) { scene in
                    if let scene { setPrismCue(.scene(scene), on: items.map(\.id)) }
                }
                Divider()
                Toggle("None", isOn: Binding(
                    get: { chosenScene == nil && one?.lightingCue == ServicePosition.noneKey },
                    set: { _ in setPrismCue(.none, on: items.map(\.id)) }))
            }
        }
    }

    private enum PrismCueChoice {
        case automatic, none
        case scene(PrismScene)
    }

    /// Saved on the plan's items, so it holds through a quit and a re-sync
    /// from Shepherd (which keeps items' actions).
    private func setPrismCue(_ choice: PrismCueChoice, on itemIDs: [String]) {
        model.updateService(serviceID) { service in
            for index in service.items.indices where itemIDs.contains(service.items[index].id) {
                guard service.items[index].itemKind != .header else { continue }
                switch choice {
                case .automatic:
                    service.items[index].actions = PrismScenes.settingItemScene(nil, in: service.items[index].actions)
                    service.items[index].lightingCue = nil
                case .none:
                    service.items[index].actions = PrismScenes.settingItemScene(nil, in: service.items[index].actions)
                    service.items[index].lightingCue = ServicePosition.noneKey
                case .scene(let scene):
                    service.items[index].actions = PrismScenes.settingItemScene(scene, in: service.items[index].actions)
                    service.items[index].lightingCue = nil
                }
            }
        }
    }

    /// A Prism scene dragged from the top bar onto an item (and the rest of
    /// the selection, when the item is part of it).
    private func dropPrismScene(_ sceneID: String, on item: ServiceItem) -> Bool {
        guard item.itemKind != .header,
              let scene = PrismLink.shared.sceneChoices(model).first(where: { $0.id == sceneID }), scene.note != nil
        else { return false }
        let ids = marks.multi.contains(item.id) ? Array(marks.multi) : [item.id]
        setPrismCue(.scene(scene), on: ids)
        DiagnosticsStore.shared.note("prism.itemCue", detail: "\(scene.name) on \(ids.count) item(s)")
        return true
    }

    /// Right-click › Lighting Cue: Automatic (what the plan works out),
    /// any position, or None.
    @ViewBuilder
    private func lightingMenu(_ item: ServiceItem, service: Service, position: ServicePosition? = nil) -> some View {
        let automatic = automaticPosition(item, in: service, current: position)
        Menu("Lighting Cue") {
            Picker("Lighting Cue", selection: Binding(
                get: { item.lightingCue ?? "" },
                set: { setLightingCue($0.isEmpty ? nil : $0, on: item.id) }
            )) {
                Text(automatic.map { "Automatic (\($0.title))" } ?? "Automatic (None)").tag("")
                Divider()
                ForEach(ServiceLighting.choices(model), id: \.key) { choice in
                    Text(choice.title).tag(choice.key)
                }
                Divider()
                Text("None").tag(ServicePosition.noneKey)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
    }

    /// The position the plan gives the item when it hasn't chosen one.
    private func automaticPosition(_ item: ServiceItem, in service: Service, current: ServicePosition?) -> ServicePosition? {
        guard item.lightingCue != nil else {
            return item.itemKind == .header ? ServicePosition.named(item.name, customNames: customCueNames) : current
        }
        var plan = service
        if let index = plan.items.firstIndex(where: { $0.id == item.id }) { plan.items[index].lightingCue = nil }
        return ServiceLighting.positions(in: plan, model: model)[item.id]
    }

    private var customCueNames: [String] {
        LightingCueTable.customNames(in: ServiceLighting.table(model))
    }

    private func setLightingCue(_ key: String?, on itemID: String) {
        model.updateService(serviceID) { service in
            guard let index = service.items.firstIndex(where: { $0.id == itemID }) else { return }
            service.items[index].lightingCue = key
        }
    }

    /// A macro dragged from the Macros list onto a plan item.
    private func comboID(in payload: String) -> String? {
        model.indexEntry(payload)?.kind == .actionCombo ? payload : nil
    }

    private func addMacro(_ comboID: String, to item: ServiceItem) -> Bool {
        guard item.itemKind != .header, item.actions?.contains(where: { $0.comboId == comboID }) != true
        else { return false }
        var action = SlideAction(id: UUID().uuidString, kind: .fireCombo)
        action.comboId = comboID
        setActions((item.actions ?? []) + [action], on: item.id)
        return true
    }

    private func setActions(_ actions: [SlideAction]?, on itemID: String) {
        model.updateService(serviceID) { service in
            guard let index = service.items.firstIndex(where: { $0.id == itemID }) else { return }
            service.items[index].actions = actions?.isEmpty == false ? actions : nil
        }
    }

    private func displayName(_ item: ServiceItem) -> String {
        if item.isCountdown == true {
            return model.entry(item.refId).map { "Countdown · \($0.name)" } ?? "Countdown"
        }
        return model.entry(item.refId)?.name ?? item.name
    }

    private func getLyricsButton(_ item: ServiceItem) -> some View {
        GetLyricsButton(model: model, serviceID: serviceID, item: item)
    }

    // MARK: Row geometry

    /// Every row is this tall, its content filling it, so the highlight and
    /// the header bands can be drawn from the content's frame alone.
    static let rowHeight: CGFloat = 26
    /// No insets of the list's own: the inset list's margin already puts
    /// content 16 from the edge, and the rows fill their height.
    static let rowInsets = EdgeInsets()
    /// Bands, fills and the highlight sit 8 from the list's edges and leave
    /// a point between rows, so text has 8 either side inside them.
    static let rowBackgroundInsets = EdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8)
    static let rowShape = RoundedRectangle(cornerRadius: 10, style: .continuous)

    /// The highlight's rectangle for a row whose content has this frame.
    static func highlightRect(for content: CGRect) -> CGRect {
        CGRect(
            x: content.minX - rowBackgroundInsets.leading + rowInsets.leading,
            y: content.minY + rowBackgroundInsets.top,
            width: content.width + rowBackgroundInsets.leading + rowBackgroundInsets.trailing,
            height: content.height - rowBackgroundInsets.top - rowBackgroundInsets.bottom)
    }

    /// Whether `item` is live, asked by the row's badge and background
    /// when they draw: read here, every fire or clear re-ran the whole list.
    private func liveCheck(_ item: ServiceItem) -> RunOrderLive {
        RunOrderLive(controls: controls, kind: item.itemKind, itemID: item.id, refID: item.refId)
    }

    private func rule(_ tint: Color?) -> some View {
        Rectangle()
            .fill(tint?.opacity(0.5) ?? Color(nsColor: .separatorColor).opacity(0.4))
            .frame(height: 1)
            .frame(maxWidth: .infinity)
    }

    private static let headerColors: [(name: String, hex: String)] = [
        ("Red", "#FF5F57FF"), ("Orange", "#FFA344FF"), ("Yellow", "#FFD60AFF"),
        ("Green", "#32D74BFF"), ("Blue", "#4B9BFFFF"), ("Purple", "#BF5AF2FF"),
    ]

    @ViewBuilder
    private func headerColorMenu(_ item: ServiceItem) -> some View {
        Menu("Color") {
            Toggle("None", isOn: Binding(
                get: { item.colorHex == nil },
                set: { _ in
                    model.setServiceHeaderColor(serviceID, itemID: item.id, colorHex: nil)
                }
            ))
            Divider()
            ForEach(Self.headerColors, id: \.hex) { color in
                Toggle(color.name, isOn: Binding(
                    get: { item.colorHex == color.hex },
                    set: { _ in
                        model.setServiceHeaderColor(
                            serviceID, itemID: item.id, colorHex: color.hex
                        )
                    }
                ))
            }
        }
    }

    private func importMediaIntoService() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image, .movie, .video]
        panel.begin { response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { @MainActor in
                let before = Set(model.entries(in: .media).map(\.id))
                await model.importFiles(urls)
                let added = model.entries(in: .media).map(\.id).filter { !before.contains($0) }
                for id in added {
                    model.addServiceItem(serviceID, refID: id)
                }
            }
        }
    }

    private func hiddenGroupRow(count: Int) -> some View {
        HStack(spacing: 6) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { showHidden.toggle() }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(showHidden ? 0 : -90))
                    .frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(showHidden ? "Collapse" : "Expand")
            rule(nil)
            Text("HIDDEN (\(count))")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color.secondary.opacity(0.8))
                .tracking(0.6)
                .layoutPriority(1)
            rule(nil)
            Color.clear.frame(width: 14, height: 1)
        }
        .padding(.top, 6)
        .contentShape(Rectangle())
    }

    private func hiddenRow(_ item: ServiceItem) -> some View {
        HStack(spacing: 8) {

            Text(item.itemKind == .header ? item.name.uppercased() : displayName(item))
                .font(item.itemKind == .header ? .caption2.weight(.semibold) : .body)
                .tracking(item.itemKind == .header ? 0.6 : 0)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(.tertiary)
            Spacer(minLength: 4)
            if !runOnly {
                Button("Unhide") {
                    model.setServiceItemHidden(serviceID, itemID: item.id, hidden: false)
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            if !runOnly {
                Button("Unhide") {
                    model.setServiceItemHidden(serviceID, itemID: item.id, hidden: false)
                }
                Divider()
                removeButton(item)
            }
        }
    }

    private func removeButton(_ item: ServiceItem) -> some View {
        Button("Remove from Service", role: .destructive) { requestRemoval([item.id]) }
    }

    private func requestRemoval(_ ids: [String]) {
        guard let service = try? model.service(serviceID) else { return }
        let removal = RunOrderSelection.removal(of: ids, in: service.items)
        guard removal.count > 0 else { return }
        for item in removal.local + removal.synced {
            model.removeServiceItem(serviceID, itemID: item.id)
        }
        deselect(removal.ids)
    }

    private func hide(_ ids: [String]) {
        for id in ids {
            model.setServiceItemHidden(serviceID, itemID: id, hidden: true)
        }
        deselect(ids)
    }

    private func deselect(_ ids: [String]) {
        let wasSelected = !marks.selection.isDisjoint(with: ids)
        marks.selection.subtract(ids)
        if !wasSelected, let current = selectedItemID, ids.contains(current) {
            selectedItemID = nil
        }
    }

    @ViewBuilder
    private func arrangementMenu(_ item: ServiceItem) -> some View {

        let arrangements = model.presentation(item.refId)?.arrangements
        if let arrangements, !arrangements.isEmpty {
            Menu("Arrangement") {
                Toggle(
                    "Default",
                    isOn: Binding(
                        get: { item.arrangementId?.isEmpty ?? true },
                        set: { _ in
                            model.setServiceItemArrangement(
                                serviceID, itemID: item.id, arrangementID: nil
                            )
                        }
                    )
                )
                Divider()
                ForEach(arrangements, id: \.id) { arrangement in
                    Toggle(
                        arrangement.name,
                        isOn: Binding(
                            get: { item.arrangementId == arrangement.id },
                            set: { _ in
                                model.setServiceItemArrangement(
                                    serviceID, itemID: item.id, arrangementID: arrangement.id
                                )
                            }
                        )
                    )
                }
            }
        }
    }

    /// Anything besides headers and the shared pre-service slideshow.
    static func hasContent(_ items: [ServiceItem]) -> Bool {
        items.contains { $0.itemKind != .header && $0.isPreService != true }
    }

    private var emptyPlanPrompt: some View {
        VStack(spacing: 10) {
            Text("Nothing in this plan yet")
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
            Button("Add Presentations…", systemImage: "books.vertical") { addingFromLibrary = true }
                .buttonStyle(.glassProminent)
                .tint(HopeStyle.blue)
            Text("Or drag them in from the library.")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(.top, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var addBar: some View {
        HStack(spacing: 10) {
            Menu {
                if let planAdds {
                    Button("Presentation from Library…", systemImage: "books.vertical") { addingFromLibrary = true }
                    Divider()
                    Button("Header…", systemImage: "textformat") { addingHeader = true }
                    Divider()
                    Button("Song", systemImage: "music.note", action: planAdds.song)
                    Button("Presentation", systemImage: "rectangle.on.rectangle", action: planAdds.deck)
                    Button("Slideshow", systemImage: "play.rectangle.on.rectangle", action: planAdds.slideshow)
                    Button("Video or Image…", systemImage: "film", action: planAdds.media)
                    Button("Message Notes…", systemImage: "text.book.closed", action: planAdds.message)
                } else {
                Button("Presentation from Library…") { addingFromLibrary = true }
                Divider()
                Button("New Slides Presentation") {
                    if let id = model.createEntity(in: .presentations) {
                        model.addServiceItem(serviceID, refID: id)
                    }
                }
                Button("New Media Item…") { importMediaIntoService() }
                Button("Header…") { addingHeader = true }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .medium))
                    Text("Add Item")
                }
            }
            refreshLyricsButton
            Spacer()
            AnthemPlanSummary(model: model, serviceID: serviceID)
            if let service = try? model.service(serviceID) {
                Text(itemCountLabel(service))
                    .font(.caption.monospacedDigit())
                    .contentTransition(.numericText())
                    .animation(HopeMotion.ui, value: itemCountLabel(service))
                    .foregroundStyle(.tertiary)
            }
        }
        .buttonStyle(.borderless)
        .menuStyle(.borderlessButton)
        .controlSize(.small)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 12)
        .padding(.trailing, ShellMetrics.rowLeading)
        .padding(.vertical, 8)
    }

    /// Checks Shepherd for this plan's lyrics and chords now.
    @ViewBuilder
    private var refreshLyricsButton: some View {
        let fetcher = LyricsFetcher.shared
        if fetcher.refreshingPlanID == serviceID {
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text("Checking Shepherd…").foregroundStyle(.secondary)
            }
        } else if !runOnly {
            Button {
                Task { await fetcher.refreshFromShepherd(planID: serviceID, model: model) }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                    Text("Lyrics")
                }
            }
            .disabled(fetcher.refreshingPlanID != nil)
            .help(["Check Shepherd now for this plan's lyrics and chords: imports songs that have no slides and updates songs from Shepherd.",
                   fetcher.refreshSummary].compactMap { $0 }.joined(separator: "\n\nLast check: "))
        }
    }

    private func itemCountLabel(_ service: Service) -> String {
        let count = service.items.filter { $0.itemKind != .header }.count
        return count == 1 ? "1 item" : "\(count) items"
    }

    private func arrangementName(_ item: ServiceItem) -> String? {

        guard let id = item.arrangementId, !id.isEmpty,
              let presentation = model.presentation(item.refId)
        else { return nil }
        return presentation.arrangements?.first { $0.id == id }?.name
    }
}

struct ServiceItemDetailView: View {
    let model: AppModel
    let render: RenderContext?
    let controls: ServiceControls?
    let serviceID: String
    let itemID: String?

    var body: some View {
        if let itemID,
           let service = try? model.service(serviceID),
           let item = service.items.first(where: { $0.id == itemID }),
           item.itemKind != .header {
            switch item.itemKind {
            case .presentation:
                PresentGridView(
                    model: model, render: render, controls: controls,
                    presentationID: item.refId, arrangementId: item.arrangementId,
                    contextID: item.id,
                    serviceID: serviceID, serviceItem: item
                )
                .id(item.id)
                .inputRegion(InputTrailRecorder.grid)
            case .media:
                MediaFireView(model: model, controls: controls, mediaID: item.refId, serviceItemID: item.id)
            case .audio:
                AudioFireView(model: model, controls: controls, audioID: item.refId)
            case .playlist:
                PlaylistFireView(model: model, controls: controls, playlistID: item.refId)
            case .header:
                EmptyView()
            case .info:

                ContentUnavailableView(
                    "Not Linked", systemImage: "link",
                    description: Text("This item isn't linked to a presentation or media yet.")
                )
            }
        } else {
            HopeEmptyState(title: "No Item Selected", symbol: "rectangle.grid.3x2",
                           message: "Pick an item in the plan to see its slides.")
        }
    }
}

struct LibrarySearchSheet: View {
    let model: AppModel
    let serviceID: String
    /// The kinds it starts on (Media from Add to Plan); empty is everything.
    var initialScopes: Set<LibrarySection> = []
    /// Where a click puts the item; without it, at the end of the plan.
    var onAdd: ((LibraryIndex.Entry) -> Void)? = nil
    /// Offers Import File… for media not in the library yet.
    var onImportFile: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var scopes: Set<LibrarySection> = []

    @State private var searchHits: [LibraryIndex.Hit] = []
    @FocusState private var fieldFocused: Bool

    private var addableTabs: [LibrarySection] { [.presentations, .media] }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .imageScale(.small)
                    TextField("Search the library", text: $searchText)
                        .textFieldStyle(.plain)
                        .focused($fieldFocused)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    Color.primary.opacity(0.06),
                    in: RoundedRectangle.standard(CornerStandard.element)
                )
                Menu {
                    ForEach(addableTabs) { section in
                        Toggle(section.displayName, isOn: Binding(
                            get: { scopes.isEmpty || scopes.contains(section) },
                            set: { include in
                                var next = scopes.isEmpty ? Set(addableTabs) : scopes
                                if include { next.insert(section) } else { next.remove(section) }
                                scopes = next.count == addableTabs.count ? [] : next
                            }
                        ))
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                        .imageScale(.small)
                        .foregroundStyle(scopes.isEmpty ? .secondary : .primary)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                if let onImportFile {
                    Button("Import File…") {
                        dismiss()
                        onImportFile()
                    }
                }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
            Divider()
            resultsList
        }
        .frame(width: 400, height: 420)
        .onAppear {
            scopes = initialScopes.count == addableTabs.count ? [] : initialScopes
            fieldFocused = true
        }
        .task(id: searchText) {
            searchHits = await model.search(searchText)
        }
    }

    @ViewBuilder
    private var resultsList: some View {
        let hits = results
        List(hits, id: \.entry.id) { hit in
            Button {
                if let onAdd {
                    onAdd(hit.entry)
                } else {
                    model.addServiceItem(serviceID, refID: hit.entry.id)
                }
            } label: {
                HStack(alignment: .firstTextBaseline) {
                    Glyph(
                        kind: hit.entry.kind == .presentation ? .presentations : .media,
                        size: 13
                    )
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(hit.entry.name)
                        if let snippet = hit.snippet {
                            Text(snippet)
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    if let used = hit.entry.lastUsedAt {
                        Text("Used \(used, format: .relative(presentation: .named))")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Image(systemName: "plus.circle")
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .overlay {
            if hits.isEmpty {
                if searchText.isEmpty {
                    ContentUnavailableView(
                        "Search the Library", systemImage: "magnifyingglass",
                        description: Text("Matches names and lyrics; click a result to add it.")
                    )
                } else {
                    ContentUnavailableView.search(text: searchText)
                }
            }
        }
    }

    private var results: [LibraryIndex.Hit] {
        let hits = searchText.isEmpty
            ? addableTabs.flatMap { section in
                model.entries(in: section).map { LibraryIndex.Hit(entry: $0, snippet: nil) }
            }
            : searchHits
        return hits.filter { hit in
            guard [.presentation, .media, .audio].contains(hit.entry.kind) else { return false }
            let section: LibrarySection = hit.entry.kind == .presentation ? .presentations : .media
            return scopes.isEmpty || scopes.contains(section)
        }
    }
}

/// Right-click › Slideshow: how long each slide stays up, and what happens
/// after the last one (loop, or move on to the next item in the plan).
struct SlideshowMenu: View {
    let model: AppModel
    let presentationID: String

    var body: some View {
        let advance = model.presentation(presentationID)?.autoAdvance
        Menu("Slideshow") {
            Toggle("Off", isOn: Binding(get: { advance == nil }, set: { _ in set(nil) }))
            Divider()
            ForEach([3.0, 5, 8, 10, 15, 20, 30, 60], id: \.self) { seconds in
                Toggle("\(Int(seconds)) seconds per slide", isOn: Binding(
                    get: { advance?.delaySeconds == seconds },
                    set: { _ in set(AutoAdvance(delaySeconds: seconds, loopToStart: advance?.loopToStart ?? true)) }))
            }
            if let advance {
                Divider()
                Toggle("Loop back to the first slide", isOn: Binding(
                    get: { advance.loopToStart ?? false },
                    set: { _ in set(AutoAdvance(delaySeconds: advance.delaySeconds, loopToStart: true)) }))
                Toggle("Go to the next item after the last slide", isOn: Binding(
                    get: { !(advance.loopToStart ?? false) },
                    set: { _ in set(AutoAdvance(delaySeconds: advance.delaySeconds, loopToStart: false)) }))
            }
        }
    }

    private func set(_ advance: AutoAdvance?) {
        model.updatePresentation(presentationID) { $0.autoAdvance = advance }
    }
}

/// A planned song with no slides: one click fetches them, from Shepherd
/// or SongSelect (see LyricsFetcher). On its plan-list row and on the
/// whole-plan page.
struct GetLyricsButton: View {
    let model: AppModel
    let serviceID: String
    let item: ServiceItem

    @Environment(\.runOnly) private var runOnly

    var body: some View {
        let fetcher = LyricsFetcher.shared
        if fetcher.waitingItemID == item.id {
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Button("Cancel") { fetcher.cancel() }
                    .buttonStyle(.borderless)
                    .font(.caption2)
            }
            .help(fetcher.status ?? "")
        } else {
            Button {
                Task { await fetcher.getLyrics(for: item, planID: serviceID, model: model) }
            } label: {
                Label("Get Lyrics", systemImage: "text.badge.plus")
                    .font(.caption2.weight(.semibold))
                    .labelStyle(.titleAndIcon)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color.orange.opacity(0.18), in: Capsule())
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .disabled(runOnly || fetcher.waitingItemID != nil)
            .help("No slides for this song yet. Looks in Shepherd; if it isn't there, opens the song in SongSelect inside Screens and imports what you download. Right-click the song to type the lyrics instead.")
        }
    }
}

/// Typing a song's words by hand, for songs SongSelect can't give us: an
/// unlinked song gets an empty one to type into; a linked song opens its
/// lyrics. Both land in the song editor, where section names go on their
/// own lines.
struct SongLyricsMenuItems: View {
    let model: AppModel
    let serviceID: String
    let item: ServiceItem

    var body: some View {
        if item.itemKind == .info, item.refId.isEmpty, item.mxuSongTitle != nil {
            Button("Type Lyrics\u{2026}") {
                guard let id = LyricsFetcher.shared.startTypedLyrics(for: item, planID: serviceID, model: model)
                else { return }
                open(id)
            }
        } else if item.itemKind == .presentation,
                  model.presentation(item.refId)?.presentationKind == .song {
            Button("Edit Lyrics\u{2026}") { open(item.refId) }
        }
    }

    private func open(_ id: String) {
        model.openInEditor(entryID: id)
        HotDefaults.setAppMode(.edit)
    }
}

/// What the plan window's add menu can make.
struct PlanAddActions {
    var song: () -> Void
    var deck: () -> Void
    var slideshow: () -> Void
    var media: () -> Void
    var message: () -> Void
}

/// The item the slides are on, marked in the plan list by one rounded
/// highlight that springs from row to row with a little overshoot, like the
/// iPhone's Dynamic Island, as the selection moves or the whole-plan page
/// scrolls to another item. It's drawn in two layers from the same frame:
/// the fill under the rows and the edge over them. Reduce Motion fades it
/// out at one row and in at the next instead.
private struct CurrentItemHighlight: View {
    enum Layer { case fill, edge }
    let layer: Layer
    /// The row's content frame, in global coordinates.
    let frame: CGRect?
    let itemID: String?
    let reduceMotion: Bool

    var body: some View {
        GeometryReader { proxy in
            if let frame {
                let origin = proxy.frame(in: .global).origin
                let rect = RunOrderList.highlightRect(for: frame)
                Group {
                    switch layer {
                    case .fill:
                        RunOrderList.rowShape.fill(Color.accentColor.opacity(0.30))
                    case .edge:
                        RunOrderList.rowShape.strokeBorder(Color.accentColor.opacity(0.75), lineWidth: 1)
                    }
                }
                .frame(width: max(rect.width, 0), height: max(rect.height, 0))
                .position(x: rect.midX - origin.x, y: rect.midY - origin.y)
                // With Reduce Motion each row's highlight is its own view,
                // so a change of item fades rather than moves.
                .id(reduceMotion ? itemID : nil)
                .transition(.opacity)
            }
        }
        .clipped()
        .allowsHitTesting(false)
        // Only a change of item animates; the list scrolling under it doesn't.
        .animation(HopeMotion.bubble(reduced: reduceMotion), value: itemID)
    }
}

/// Turns off the plan list's own selection highlight, so the one drawn by
/// CurrentItemHighlight is the only one. SwiftUI's List is an outline view
/// underneath; this finds the one whose scroll view has this view's frame
/// (it sits in the list's background) and sets its highlight style to none.
/// Selection itself, the keyboard and multi-select are untouched.
struct NativeSelectionHidden: NSViewRepresentable {
    final class Finder: NSView {
        private weak var table: NSTableView?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            schedule()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            schedule()
        }

        func schedule() {
            // After SwiftUI has put the list's own views in the window.
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        private func apply() {
            if let table, table.window === window {
                if table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }
                return
            }
            guard let window, let root = window.contentView, !bounds.isEmpty else { return }
            let mine = convert(bounds, to: nil)
            table = Self.table(in: root, matching: mine)
            table?.selectionHighlightStyle = .none
        }

        private static func table(in view: NSView, matching frame: CGRect) -> NSTableView? {
            if let table = view as? NSTableView, let scroll = table.enclosingScrollView {
                let theirs = scroll.convert(scroll.bounds, to: nil)
                if abs(theirs.midX - frame.midX) < 2, abs(theirs.midY - frame.midY) < 2,
                   abs(theirs.width - frame.width) < 4, abs(theirs.height - frame.height) < 4 {
                    return table
                }
            }
            for subview in view.subviews {
                if let found = table(in: subview, matching: frame) { return found }
            }
            return nil
        }
    }

    func makeNSView(context: Context) -> Finder { Finder() }

    func updateNSView(_ nsView: Finder, context: Context) {
        nsView.schedule()
    }
}

/// A plan row's drop. Every row takes a dragged id (a macro, a slide, the
/// countdown's video) and is outlined while it would take it. The countdown's
/// row also takes a video file from the Finder, which a String drop can't
/// carry, so it reads the drag pasteboard instead.
private struct PlanRowDrop: ViewModifier {
    let runOnly: Bool
    let isCountdown: Bool
    let accepts: (String?) -> Bool
    let perform: (String?) -> Bool
    let acceptsFiles: ([URL]) -> Bool
    let performFiles: ([URL]) -> Bool
    let targeted: (Bool) -> Void

    func body(content: Content) -> some View {
        if isCountdown {
            content.onDrop(of: [.plainText, .fileURL], delegate: PayloadDropDelegate(
                enabled: !runOnly,
                accepts: { $0.files.isEmpty ? accepts($0.text) : acceptsFiles($0.files) },
                targeted: targeted,
                performText: { !runOnly && perform($0) },
                performFiles: { !runOnly && performFiles($0) }
            ))
        } else {
            content.dropDestination(for: String.self) { payloads, _ in
                perform(payloads.first)
            } isTargeted: { over in
                // Read off the drag itself: isTargeted doesn't say what's coming.
                targeted(over && accepts(NSPasteboard(name: .drag).string(forType: .string)))
            }
        }
    }
}

// MARK: What the plan list's rows read for themselves

/// The plan list's selection, the current item, the row under a drag and
/// each row's frame. The list's body reads only `multi`, which changes when
/// a multi-selection starts or ends, not on each click.
@MainActor @Observable final class RunOrderMarks {
    var selection: Set<String> = [] {
        didSet {
            let next = selection.count > 1 ? selection : []
            if next != multi { multi = next }
        }
    }
    /// The selection while more than one item is in it, else empty: what a
    /// row's menu and a bulk action go by.
    private(set) var multi: Set<String> = []
    /// The item the slides follow (the list's `selectedItemID`).
    var current: String?
    var dropTarget: String?
    let frames = RowFrameStore()
    /// Each row's Actions bolt, so a press on one is taken before the list
    /// selects the row.
    let bolts = RowFrameStore()
}

/// Whether a plan row's item is live, asked by the views that show it.
struct RunOrderLive {
    let controls: ServiceControls?
    let kind: ServiceItemKind
    let itemID: String
    let refID: String

    @MainActor var isLive: Bool {
        guard let controls else { return false }
        switch kind {
        case .presentation: return controls.liveContextID == itemID
        case .media: return controls.isMediaLive(refID)
        case .audio: return controls.state.liveAudio.contains { $0.audioItemId == refID }
        case .playlist: return controls.state.liveAudio.contains { $0.playlistId == refID }
        case .header, .info: return false
        }
    }
}

/// A plan row's background. A header's colored band, ringed while it's one
/// of several selected; an item's lighter fill while one of several
/// selected, else a faint one while it's live.
private struct RunOrderRowBackground: View {
    let itemID: String
    /// A header's band color; nil for an item.
    let band: Color?
    let live: RunOrderLive?
    let marks: RunOrderMarks

    var body: some View {
        // Selected along with others, for a multi-item action: lighter than
        // the highlight, which stays on the one item the slides follow.
        let extra = marks.multi.contains(itemID) && itemID != marks.current
        if let band {
            RunOrderList.rowShape
                .fill(band)
                .overlay(RunOrderList.rowShape.strokeBorder(
                    Color.accentColor.opacity(extra ? 0.8 : 0), lineWidth: 1.5))
                .padding(RunOrderList.rowBackgroundInsets)
        } else if extra {
            RunOrderList.rowShape
                .fill(Color.accentColor.opacity(0.16))
                .padding(RunOrderList.rowBackgroundInsets)
        } else if live?.isLive == true {
            RunOrderList.rowShape
                .fill(Color.primary.opacity(0.08))
                .padding(RunOrderList.rowBackgroundInsets)
        }
    }
}

private struct LiveItemKindBadge: View {
    let kind: HopeStyle.ItemKind
    let live: RunOrderLive

    var body: some View {
        ItemKindBadge(kind: kind, live: live.isLive)
    }
}

/// The ring round the row a drag is over.
private struct RunOrderDropRing: View {
    let itemID: String
    let marks: RunOrderMarks

    var body: some View {
        RoundedRectangle.standard(CornerStandard.element)
            .strokeBorder(Color.accentColor, lineWidth: 1.5)
            .padding(-4)
            .opacity(marks.dropTarget == itemID ? 1 : 0)
    }
}

/// The current item's highlight, following its row's frame.
private struct RunOrderHighlight: View {
    let layer: CurrentItemHighlight.Layer
    let marks: RunOrderMarks
    let reduceMotion: Bool

    var body: some View {
        CurrentItemHighlight(
            layer: layer, frame: marks.frames.followedFrame, itemID: marks.current,
            reduceMotion: reduceMotion)
    }
}

/// Follows the list's current item: mirrors it into the marks for the
/// highlight and backgrounds, scrolls to it when it moves, and passes the
/// change on. Here, so the list's body doesn't read it.
private struct RunOrderCurrentFollow: ViewModifier {
    @Binding var selectedItemID: String?
    let marks: RunOrderMarks
    let scrollTo: (String) -> Void
    let changed: (String?) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: selectedItemID, initial: true) { _, id in
                marks.current = id
                marks.frames.followedID = id
            }
            .onChange(of: selectedItemID) { _, id in
                if let id { scrollTo(id) }
                changed(id)
            }
    }
}

private struct RunOrderSelectionFollow: ViewModifier {
    let marks: RunOrderMarks
    let changed: (Set<String>) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: marks.selection) { _, selection in changed(selection) }
    }
}

/// The plan list's current item, carried as a plain value so the list
/// isn't subscribed to it (see `RunOrderList.currentItem`).
struct RunOrderCurrentItem {
    let binding: Binding<String?>
    init(_ binding: Binding<String?>) { self.binding = binding }
}

/// A plan row's right-click menu, built when it opens. Built inline, every
/// row's menu (its lighting choices, arrangements, media cues) was made
/// again each time the list redrew its rows, as it does on every click.
private struct RunOrderMenu<Content: View>: View {
    let content: () -> Content

    var body: some View { content() }
}
