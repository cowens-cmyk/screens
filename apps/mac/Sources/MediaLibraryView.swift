import AVFoundation
import AppKit
import PresenterCore
import SwiftUI
import UniformTypeIdentifiers

/// The slide editor that's open in the main window, so the Media Library
/// (its own window, where the editor's focused value doesn't reach) can put
/// a background on the slide being edited.
@MainActor @Observable
final class SlideEditorRegistry {
    static let shared = SlideEditorRegistry()

    private(set) weak var editor: SlideEditorModel?

    func note(_ editor: SlideEditorModel?) {
        self.editor = editor
    }

    func forget(_ editor: SlideEditorModel?) {
        if let editor, self.editor === editor { self.editor = nil }
    }

    /// The editor, when it has a slide (not a theme) to take a background.
    var backgroundTarget: SlideEditorModel? {
        guard let editor, !editor.isThemeEditor, editor.selectedSlideID != nil else { return nil }
        return editor
    }
}

/// Right-click › When It Ends on a video, wherever it's shown: the plan, the
/// fire view, the library and the Media Library. The category's default is
/// marked; choosing it puts the video back on its category's default, so
/// moving it to another category changes it too.
struct WhenItEndsMenu: View {
    let model: AppModel
    let mediaID: String

    var body: some View {
        if let item = model.media(mediaID), item.mediaKind == .video {
            let current = item.endChoice
            let fallback = item.defaultEndChoice
            Menu("When It Ends") {
                ForEach(MediaEndChoice.allCases) { choice in
                    Toggle(choice == fallback ? "\(choice.title) (Default)" : choice.title, isOn: Binding(
                        get: { current == choice },
                        set: { _ in
                            let chosen: MediaEndChoice? = choice == fallback ? nil : choice
                            model.updateMedia(mediaID) { $0.choose(chosen) }
                        }))
                }
            }
        }
    }
}

/// Window › Media Library (⇧⌘M), or Media Library in the Media tab of the
/// library: worship backgrounds, countdowns, videos, sermon slides, images
/// and audio, each a folder in the library. Drag a tile onto the plan to add
/// it, or onto a slide to make it the background; drop files on a category
/// to import them there.
///
/// Worship Backgrounds also holds packs: a folder dragged in from Finder
/// becomes one tile, named after the folder, that opens to its backgrounds.
///
/// Given `picking`, the same browser picks pictures and videos for new
/// slides (Add Slide › From Media Library…): click to pick, double-click to
/// add one, and nothing is renamed, moved or dragged from it.
struct MediaLibraryView: View {
    let model: AppModel
    var picking: MediaLibraryPicking? = nil
    /// The Media tab of the main window: the categories sit beside the grid
    /// in the page itself. A split view there would reach up under the
    /// window's toolbar and fold its sidebar away.
    var embedded = false
    /// The header's measured width, which picks its full or narrow row.
    @State private var headerWidth: CGFloat = 0

    @Environment(\.runOnly) private var runOnly
    @Environment(\.openWindow) private var openWindow

    @HotDefault("mediaLibrary.category") private var shownRaw = Shown.all.rawValue
    @HotDefault("mediaLibrary.tileWidth") private var tileWidth = 180.0

    @State private var searchText = ""
    /// The selected tiles, read only by the tiles and the bar under them.
    @State private var selector = MediaBinSelector()
    @FocusState private var searching: Bool
    /// The tile under the pointer and the one previewing, read only by the
    /// tiles: as `@State` here every pointer move over the grid re-ran the
    /// whole bin, its sorting and filtering included.
    @State private var hover = MediaBinHover()
    @State private var dropTarget: String?
    @State private var renameTarget: LibraryIndex.Entry?
    @State private var renameText = ""
    @State private var deleteTargets: [LibraryIndex.Entry] = []
    @State private var deleteUsedCount = 0
    @State private var settingsTarget: MediaSettingsTarget?
    @State private var picked: [String] = []
    /// The Worship Backgrounds pack being looked at, by name; nil at the top.
    @State private var openPackName: String?
    @State private var packRenameTarget: BackgroundPacks.Pack?
    @State private var packRenameText = ""
    @State private var packDeleteTarget: BackgroundPacks.Pack?
    @State private var packDeleteUsedCount = 0
    @State private var newPackTargets: [LibraryIndex.Entry] = []
    @State private var newPackText = ""
    /// New Category… (an empty definition) or Edit Category….
    @State private var categoryEditor: CategoryEditorTarget?
    @State private var categoryDeleteTarget: MediaCategoryDefinition?

    /// All Media, one category, or one of the church's own categories (by
    /// its name); stored so the window opens where it was left.
    enum Shown: Hashable {
        case all
        case category(MediaLibraryCategory)
        case custom(String)

        private static let customPrefix = "custom:"

        var rawValue: String {
            switch self {
            case .all: "all"
            case .category(let category): category.rawValue
            case .custom(let name): Self.customPrefix + name
            }
        }

        init(rawValue: String) {
            if rawValue.hasPrefix(Self.customPrefix) {
                self = .custom(String(rawValue.dropFirst(Self.customPrefix.count)))
            } else {
                self = MediaLibraryCategory(rawValue: rawValue).map(Shown.category) ?? .all
            }
        }

        var title: String {
            switch self {
            case .all: "All Media"
            case .category(let category): category.title
            case .custom(let name): name
            }
        }
    }

    private var shown: Shown {
        let stored = Shown(rawValue: shownRaw)
        // Music can't be a slide.
        if picking != nil, stored == .category(.audio) { return .all }
        // A category removed (here or on another Mac) falls back to All Media.
        if case .custom(let name) = stored, customCategory(named: name) == nil { return .all }
        return stored
    }

    private func customCategory(named name: String) -> MediaCategoryDefinition? {
        model.mediaCategories.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    struct CategoryEditorTarget: Identifiable {
        let id = UUID()
        var editing: MediaCategoryDefinition?
    }

    /// The categories on the side; picking leaves out Audio.
    private var categories: [MediaLibraryCategory] {
        MediaLibraryCategory.allCases.filter { picking == nil || $0 != .audio }
    }

    var body: some View {
        let _ = BodyMeter.tick(.mediaBin)
        let media = model.entries(in: .media)
        let audio = model.entries(in: .audio)
        let browse = browsing(members(of: shown, media: media, audio: audio))
        let entries = browse.entries
        Group {
            if embedded {
                HStack(spacing: 0) {
                    // Narrower when the drawer is, so the bin itself keeps
                    // room for its header and tiles.
                    sidebar(media: media, audio: audio)
                        .scrollContentBackground(.hidden)
                        .frame(minWidth: 170, idealWidth: 244, maxWidth: 244)
                    Divider()
                    detail(entries: entries, browse: browse)
                }
            } else {
                NavigationSplitView {
                    sidebar(media: media, audio: audio)
                        .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 280)
                } detail: {
                    detail(entries: entries, browse: browse)
                        .navigationTitle("Media Library")
                        .navigationSubtitle(browse.open.map { "\(shown.title) \u{203A} \($0.name)" } ?? shown.title)
                }
                .frame(minWidth: 720, minHeight: 440)
            }
        }
        .frame(width: picking == nil ? nil : 880, height: picking == nil ? nil : 580)
        .modifier(MediaBinPreviewDelay(hover: hover))
        .alert("Rename", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
            TextField("Name", text: $renameText)
            Button("Rename") {
                if let renameTarget { model.rename(renameTarget, to: renameText) }
                renameTarget = nil
            }
            Button("Cancel", role: .cancel) { renameTarget = nil }
        }
        .confirmationDialog(
            deleteTargets.count > 1
                ? "Delete \(deleteTargets.count) items?" : "Delete \u{201C}\(deleteTargets.first?.name ?? "")\u{201D}?",
            isPresented: Binding(get: { !deleteTargets.isEmpty }, set: { if !$0 { deleteTargets = [] } }),
            titleVisibility: .visible
        ) {
            Button(deleteTargets.count > 1 ? "Delete \(deleteTargets.count) Items" : "Delete", role: .destructive) {
                model.delete(deleteTargets)
                deleteTargets = []
            }
            Button("Cancel", role: .cancel) { deleteTargets = [] }
        } message: {
            if deleteUsedCount > 0 {
                Text("Used in \(deleteUsedCount) place\(deleteUsedCount == 1 ? "" : "s"). Each shows a missing-media warning until the file is restored or replaced. This can't be undone.")
            } else {
                Text("This can't be undone.")
            }
        }
        .sheet(item: $settingsTarget) { target in
            MediaSettingsSheet(model: model, mediaID: target.id)
        }
        .alert("Rename Pack", isPresented: Binding(get: { packRenameTarget != nil }, set: { if !$0 { packRenameTarget = nil } })) {
            TextField("Name", text: $packRenameText)
            Button("Rename") {
                if let packRenameTarget { renamePack(packRenameTarget, to: packRenameText) }
                packRenameTarget = nil
            }
            Button("Cancel", role: .cancel) { packRenameTarget = nil }
        } message: {
            Text("A pack with the same name joins this one.")
        }
        .alert("New Pack", isPresented: Binding(get: { !newPackTargets.isEmpty }, set: { if !$0 { newPackTargets = [] } })) {
            TextField("Name", text: $newPackText)
            Button("Create") {
                makePack(named: newPackText, with: newPackTargets)
                newPackTargets = []
            }
            Button("Cancel", role: .cancel) { newPackTargets = [] }
        }
        .confirmationDialog(
            "Delete the \u{201C}\(packDeleteTarget?.name ?? "")\u{201D} pack?",
            isPresented: Binding(get: { packDeleteTarget != nil }, set: { if !$0 { packDeleteTarget = nil } }),
            titleVisibility: .visible
        ) {
            if let pack = packDeleteTarget {
                Button("Keep the \(packNoun.capitalized)") {
                    model.deletePack(pack, deletingBackgrounds: false, in: packCategory ?? .worshipBackgrounds)
                    if openPackName.map({ $0.caseInsensitiveCompare(pack.name) == .orderedSame }) == true { openPackName = nil }
                    packDeleteTarget = nil
                }
                Button(pack.memberIDs.count == 1 ? "Delete the \(packNounOne.capitalized)" : "Delete \(pack.memberIDs.count) \(packNoun.capitalized)", role: .destructive) {
                    model.deletePack(pack, deletingBackgrounds: true, in: packCategory ?? .worshipBackgrounds)
                    if openPackName.map({ $0.caseInsensitiveCompare(pack.name) == .orderedSame }) == true { openPackName = nil }
                    packDeleteTarget = nil
                }
            }
            Button("Cancel", role: .cancel) { packDeleteTarget = nil }
        } message: {
            if packDeleteUsedCount > 0 {
                Text("Kept, the \(packNoun) move to \((packCategory ?? .worshipBackgrounds).title). Deleted, they can't be brought back, and the \(packDeleteUsedCount) place\(packDeleteUsedCount == 1 ? "" : "s") using them show a missing-media warning.")
            } else {
                Text("Kept, the \(packNoun) move to \((packCategory ?? .worshipBackgrounds).title). Deleted, they can't be brought back.")
            }
        }
    }

    // MARK: Categories

    private func sidebar(media: [LibraryIndex.Entry], audio: [LibraryIndex.Entry]) -> some View {
        List {
            categoryRow(.all, count: members(of: .all, media: media, audio: audio).count, glyph: "square.grid.2x2")
            Section("Categories") {
                ForEach(categories) { category in
                    categoryRow(
                        .category(category),
                        count: members(of: .category(category), media: media, audio: audio).count,
                        glyph: Self.symbol(for: category))
                }
                ForEach(model.mediaCategories, id: \.name) { category in
                    categoryRow(
                        .custom(category.name),
                        count: members(of: .custom(category.name), media: media, audio: audio).count,
                        glyph: category.icon)
                    .contextMenu {
                        if !runOnly, picking == nil {
                            Button("Edit Category…") { categoryEditor = CategoryEditorTarget(editing: category) }
                            Button("Delete Category…", role: .destructive) { categoryDeleteTarget = category }
                        }
                    }
                }
                if !runOnly, picking == nil {
                    Button {
                        categoryEditor = CategoryEditorTarget(editing: nil)
                    } label: {
                        Label("New Category…", systemImage: "plus")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 2)
                }
            }
        }
        .listStyle(.sidebar)
        .sheet(item: $categoryEditor) { target in
            MediaCategoryEditor(model: model, editing: target.editing)
        }
        .confirmationDialog(
            "Delete the \u{201C}\(categoryDeleteTarget?.name ?? "")\u{201D} category?",
            isPresented: Binding(get: { categoryDeleteTarget != nil }, set: { if !$0 { categoryDeleteTarget = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete Category", role: .destructive) {
                if let categoryDeleteTarget { model.removeMediaCategory(categoryDeleteTarget) }
                categoryDeleteTarget = nil
            }
            Button("Cancel", role: .cancel) { categoryDeleteTarget = nil }
        } message: {
            Text("Nothing in it is deleted: it stays in All Media, and making the category again brings it back.")
        }
    }

    private func categoryRow(_ row: Shown, count: Int, glyph: String) -> some View {
        Button {
            shownRaw = row.rawValue
            selector.clear()
            openPackName = nil
        } label: {
            HStack(spacing: 8) {
                MediaCategoryIconView(icon: glyph)
                    .frame(width: 18)
                    .foregroundStyle(.secondary)
                Text(row.title)
                Spacer()
                Text("\(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
        .listRowBackground(
            RoundedRectangle.standard(CornerStandard.element)
                .fill(rowFill(row))
                .padding(.horizontal, 4))
        .onDrop(of: [.fileURL, .plainText], delegate: MediaLibraryDropDelegate(
            enabled: !runOnly,
            targeted: { on in
                if on { dropTarget = row.rawValue } else if dropTarget == row.rawValue { dropTarget = nil }
            },
            files: { urls in Task { await importFiles(urls, into: row) } },
            entryID: { id in file(id, into: row) }))
    }

    /// Shown while files are being added: copying a folder of videos can
    /// take minutes, and without it the bin looks like nothing happened.
    private func rowFill(_ row: Shown) -> Color {
        if dropTarget == row.rawValue { return Color.accentColor.opacity(0.35) }
        return shown == row ? Color.primary.opacity(0.1) : .clear
    }

    static func symbol(for category: MediaLibraryCategory) -> String {
        switch category {
        case .worshipBackgrounds: "sparkles.tv"
        case .countdowns: "timer"
        case .videos: "film"
        case .sermonSlides: "text.below.photo"
        case .announcements: "megaphone"
        case .images: "photo"
        case .audio: "music.note"
        }
    }

    private func members(of row: Shown, media: [LibraryIndex.Entry], audio: [LibraryIndex.Entry]) -> [LibraryIndex.Entry] {
        switch row {
        case .all: picking == nil ? media + audio : media
        case .category(.audio): audio
        case .category(let category):
            media.filter { MediaLibraryCategory.containing(folder: $0.subkind) == category }
        case .custom(let name):
            customCategory(named: name).map { category in
                media.filter { MediaCategories.containing(folder: $0.subkind, in: [category]) != nil }
            } ?? []
        }
    }

    private func searched(_ entries: [LibraryIndex.Entry]) -> [LibraryIndex.Entry] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        let matching = entries.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        guard picking != nil else {
            return matching.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        // Picking for slides, what was used last comes first.
        return matching.sorted { a, b in
            switch (a.lastUsedAt, b.lastUsedAt) {
            case let (usedA?, usedB?): usedA > usedB
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
    }

    // MARK: Packs

    /// What the grid shows: in Worship Backgrounds, the packs and then the
    /// backgrounds in no pack, or the backgrounds in the open pack. A search
    /// at the top reaches into the packs too, so a background is found
    /// wherever it's kept.
    struct Browse {
        var packs: [BackgroundPacks.Pack] = []
        var open: BackgroundPacks.Pack?
        var entries: [LibraryIndex.Entry]
        /// Every pack, for right-click › Move to Pack: listed once per
        /// pass, not once per tile.
        var allPacks: [BackgroundPacks.Pack] = []
    }

    /// The category on show when it holds packs (Worship Backgrounds,
    /// Countdowns).
    private var packCategory: MediaLibraryCategory? {
        if case .category(let category) = shown, BackgroundPacks.holdsPacks(category) { return category }
        return nil
    }

    /// "backgrounds" or "countdowns", for the pack dialogs.
    private var packNoun: String { packCategory == .countdowns ? "countdowns" : "backgrounds" }
    private var packNounOne: String { packCategory == .countdowns ? "countdown" : "background" }

    private func browsing(_ members: [LibraryIndex.Entry]) -> Browse {
        guard let category = packCategory else {
            let packs = shown == .all ? model.backgroundPacks(members).packs : []
            return Browse(entries: searched(members), allPacks: packs)
        }
        let grouped = model.backgroundPacks(members, in: category)
        if let name = openPackName, let pack = grouped.pack(named: name) {
            let inPack = Set(pack.memberIDs)
            return Browse(open: pack, entries: searched(members.filter { inPack.contains($0.id) }), allPacks: grouped.packs)
        }
        let query = searchText.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            return Browse(
                packs: grouped.packs.filter { $0.name.localizedCaseInsensitiveContains(query) },
                entries: searched(members), allPacks: grouped.packs)
        }
        let loose = Set(grouped.loose)
        return Browse(
            packs: grouped.packs, entries: searched(members.filter { loose.contains($0.id) }), allPacks: grouped.packs)
    }

    /// Back to the top of Worship Backgrounds. A tile dropped here leaves
    /// its pack.
    private var packBackButton: some View {
        Button {
            openPackName = nil
            selector.clear()
        } label: {
            Label((packCategory ?? .worshipBackgrounds).title, systemImage: "chevron.left")
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    dropTarget == "packBack" ? Color.accentColor.opacity(0.35) : .clear,
                    in: RoundedRectangle.standard(CornerStandard.element))
        }
        .buttonStyle(.borderless)
        .help("Back to all \((packCategory ?? .worshipBackgrounds).title.lowercased())")
        .onDrop(of: [.fileURL, .plainText], delegate: MediaLibraryDropDelegate(
            enabled: !runOnly,
            targeted: { on in
                if on { dropTarget = "packBack" } else if dropTarget == "packBack" { dropTarget = nil }
            },
            files: { urls in Task { await importFiles(urls, into: .category(packCategory ?? .worshipBackgrounds)) } },
            entryID: { id in file(id, into: .category(packCategory ?? .worshipBackgrounds)) }))
    }

    /// One pack: a click opens it. Tiles dropped on it join it; files and
    /// folders dropped on it are imported into it.
    @ViewBuilder
    private func packTile(_ pack: BackgroundPacks.Pack) -> some View {
        let category = packCategory ?? .worshipBackgrounds
        let folder = BackgroundPacks.folder(forPack: pack.name, in: category)
        let base = BackgroundPackTile(
            model: model, pack: pack, coverID: model.packCover(forPackFolder: folder),
            targeted: dropTarget == "pack:" + pack.id)
            .onTapGesture {
                openPackName = pack.name
                selector.clear()
            }
            // Dragged onto another pack, it goes inside it.
            .draggablePayload(runOnly || picking != nil ? nil : BackgroundPacks.dragPayload(forPackFolder: folder))
            .onDrop(of: [.fileURL, .plainText], delegate: MediaLibraryDropDelegate(
                enabled: !runOnly && picking == nil,
                targeted: { on in
                    let key = "pack:" + pack.id
                    if on { dropTarget = key } else if dropTarget == key { dropTarget = nil }
                },
                files: { urls in Task { await model.importIntoPack(urls, pack: pack.name, in: category) } },
                entryID: { id in
                    if let dragged = BackgroundPacks.packFolder(fromDrag: id) {
                        return model.nestPack(folder: dragged, into: pack, in: category)
                    }
                    return file(id, into: .category(category), pack: pack.name)
                }))
        if picking == nil {
            base.contextMenu { packTileMenu(pack) }
        } else {
            base
        }
    }

    @ViewBuilder
    private func packTileMenu(_ pack: BackgroundPacks.Pack) -> some View {
        Button("Open") { openPackName = pack.name }
        if !runOnly {
            Divider()
            Button("Rename Pack…") {
                packRenameText = pack.name
                packRenameTarget = pack
            }
            Divider()
            Button("Choose Thumbnail…") { presentCoverPanel(for: pack) }
            if model.packCover(forPackFolder: packFolder(pack)) != nil {
                Button("Use Its Own Thumbnail") { model.setPackCover(nil, forPackFolder: packFolder(pack)) }
            }
            Divider()
            Button("Delete Pack…", role: .destructive) { requestPackDelete(pack) }
        }
    }

    /// Right-click › Move to Pack on a worship background.
    private func packMenu(for entry: LibraryIndex.Entry, packs: [BackgroundPacks.Pack]) -> some View {
        packMenu(forAll: [entry], packs: packs)
    }

    @ViewBuilder
    private func packMenu(forAll entries: [LibraryIndex.Entry], packs: [BackgroundPacks.Pack]) -> some View {
        let current = Set(entries.map { BackgroundPacks.pack(ofFolder: $0.subkind)?.lowercased() })
        let category = entries.first.flatMap { MediaLibraryCategory.containing(folder: $0.subkind) } ?? .worshipBackgrounds
        Menu("Move to Pack") {
            Button("No Pack") { model.moveToPack(entries, pack: nil, in: category) }
                .disabled(current == [nil])
            if !packs.isEmpty {
                Divider()
                ForEach(packs) { pack in
                    Button(pack.name) { model.moveToPack(entries, pack: pack.name, in: category) }
                        .disabled(current == [pack.name.lowercased()])
                }
            }
            Divider()
            Button("New Pack…") {
                newPackText = ""
                newPackTargets = entries
            }
        }
    }

    private func requestPackDelete(_ pack: BackgroundPacks.Pack) {
        Task {
            packDeleteUsedCount = await model.mediaReferenceDocumentCount(of: Set(pack.memberIDs))
            packDeleteTarget = pack
        }
    }

    private func renamePack(_ pack: BackgroundPacks.Pack, to name: String) {
        let existing = model.backgroundPacks(model.entries(in: .media), in: packCategory ?? .worshipBackgrounds).packs
            .filter { $0.id != pack.id }.map(\.name)
        guard let clean = BackgroundPacks.packName(forFolderNamed: name, existing: existing) else { return }
        model.renamePack(pack, to: clean)
        if openPackName.map({ $0.caseInsensitiveCompare(pack.name) == .orderedSame }) == true { openPackName = clean }
    }

    private func makePack(named name: String, with entries: [LibraryIndex.Entry]) {
        guard let first = entries.first else { return }
        let category = MediaLibraryCategory.containing(folder: first.subkind) ?? .worshipBackgrounds
        let existing = model.backgroundPacks(model.entries(in: .media), in: category).packs.map(\.name)
        guard let clean = BackgroundPacks.packName(forFolderNamed: name, existing: existing) else { return }
        model.moveToPack(entries, pack: clean, in: category)
    }

    private func packFolder(_ pack: BackgroundPacks.Pack) -> String {
        BackgroundPacks.folder(forPack: pack.name, in: packCategory ?? .worshipBackgrounds)
    }

    /// Choose Thumbnail…: a picture from the Finder becomes the pack's tile.
    private func presentCoverPanel(for pack: BackgroundPacks.Pack) {
        let folder = packFolder(pack)
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image]
        panel.message = "Choose a picture for the \u{201C}\(pack.name)\u{201D} pack"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in await model.importPackCover(url, forPackFolder: folder) }
        }
    }

    // MARK: Grid

    private func detail(entries: [LibraryIndex.Entry], browse: Browse) -> some View {
        VStack(spacing: 0) {
            header(count: entries.count + browse.packs.count, open: browse.open)
            // In the main window the activity bar above the page already
            // shows the import; only the Media Library's own window needs
            // the line here.
            if !embedded, let line = model.activity.lines.first(where: { $0.kind == .importing }) {
                ActivityLines(lines: [line]) { model.dismissActivity($0) }
            }
            Divider()
            MediaBinScroll(clear: { selector.clear() }) {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: tileWidth, maximum: tileWidth * 1.4), spacing: 14)],
                    spacing: 16
                ) {
                    ForEach(browse.packs) { pack in
                        packTile(pack)
                    }
                    ForEach(entries) { entry in
                        // One container per tile: tile() picks between two
                        // shapes, and a bare branch in a lazy grid's row
                        // makes SwiftUI run every tile to find its shape.
                        ZStack { tile(entry, packs: browse.allPacks) }
                    }
                }
                .padding(16)
            }
            .overlay {
                if entries.isEmpty, browse.packs.isEmpty { emptyState }
            }
            .background {
                if picking == nil {
                    MediaBinKeys(
                        enabled: !runOnly,
                        selectAll: { selector.selectAll() },
                        delete: { requestDelete(selector.selected) })
                }
            }
            .onChange(of: entries.map(\.id), initial: true) { _, ids in selector.show(ids) }
            .background(dropTarget == "grid" ? Color.accentColor.opacity(0.08) : .clear)
            .onDrop(of: [.fileURL, .plainText], delegate: MediaLibraryDropDelegate(
                enabled: !runOnly,
                targeted: { on in
                    if on { dropTarget = "grid" } else if dropTarget == "grid" { dropTarget = nil }
                },
                files: { urls in Task { await importFiles(urls, into: shown, pack: browse.open?.name) } },
                entryID: { id in file(id, into: shown, pack: browse.open?.name, leavesPack: false) }))
            if picking == nil, !runOnly {
                MediaBinSelectionBar(
                    selector: selector,
                    canAdd: model.currentServiceID != nil,
                    add: { ids in model.addToCurrentService(ids.compactMap(model.indexEntry)) },
                    delete: { requestDelete($0) },
                    move: { ids in moveMenu(ids.compactMap(model.indexEntry), packs: browse.allPacks) })
            }
            if let picking {
                Divider()
                pickBar(picking)
            } else if let summary = model.lastImportSummary {
                Divider()
                Text(summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
            }
        }
    }

    private func pickBar(_ picking: MediaLibraryPicking) -> some View {
        HStack {
            Text("Click to pick, double-click to add one.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Cancel", action: picking.cancel)
                .keyboardShortcut(.cancelAction)
            Button(picked.count > 1 ? "Add \(picked.count) Slides" : "Add Slide") { picking.add(picked) }
                .keyboardShortcut(.defaultAction)
                .disabled(picked.isEmpty)
        }
        .padding(10)
    }

    /// The drawer can leave the bin narrower than the full header (a laptop
    /// with the plan and inspector docked). Then the thumbnail slider goes,
    /// search narrows and Import keeps only its icon, rather than the row
    /// running past its edge and losing Import.
    private func header(count: Int, open: BackgroundPacks.Pack?) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                headerTitle(count: count, open: open)
                Spacer()
                searchField
                    .frame(width: 200)
                thumbnailSlider
                importButton(open: open, compact: false)
            }
            HStack(spacing: 8) {
                headerTitle(count: count, open: open)
                Spacer(minLength: 4)
                searchField
                    .frame(minWidth: 70, maxWidth: 200)
                importButton(open: open, compact: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        // Chosen at the measured width, so the size probe and the real
        // layout pick the same row.
        .frame(width: headerWidth, alignment: .leading)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { headerWidth = $0 }
    }

    @ViewBuilder
    private func headerTitle(count: Int, open: BackgroundPacks.Pack?) -> some View {
        if let open {
            packBackButton
            Text(open.name)
                .font(.headline)
                .lineLimit(1)
        } else {
            Text(shown.title)
                .font(.headline)
                .lineLimit(1)
        }
        Text("\(count)")
            .font(.callout.monospacedDigit())
            .foregroundStyle(.tertiary)
    }

    private var searchField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .imageScale(.small)
            TextField("Search", text: $searchText)
                .textFieldStyle(.plain)
                .focused($searching)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .imageScale(.small)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle.standard(CornerStandard.element))
    }

    private var thumbnailSlider: some View {
        HStack(spacing: 6) {
            Image(systemName: "square.grid.3x3")
                .imageScale(.small)
                .foregroundStyle(.secondary)
            Slider(value: $tileWidth, in: 120...320)
                .controlSize(.small)
                .frame(width: 110)
            Image(systemName: "square.grid.2x2")
                .foregroundStyle(.secondary)
        }
        .help("Thumbnail size")
    }

    @ViewBuilder
    private func importButton(open: BackgroundPacks.Pack?, compact: Bool) -> some View {
        if !runOnly {
            Button {
                presentImportPanel(pack: open?.name)
            } label: {
                if compact {
                    Label("Import…", systemImage: "square.and.arrow.down").labelStyle(.iconOnly)
                } else {
                    Label("Import…", systemImage: "square.and.arrow.down")
                }
            }
            .help("Import…")
            .disabled(model.isImporting)
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(searchText.isEmpty ? "Nothing in \(shown.title)" : "No Matches", systemImage: shownSymbol)
        } description: {
            if !searchText.isEmpty {
                Text("Nothing here is named \u{201C}\(searchText)\u{201D}.")
            } else if !runOnly {
                Text(emptyInvite)
            }
        } actions: {
            if searchText.isEmpty, !runOnly {
                Button("Import…") { presentImportPanel(pack: nil) }
            }
        }
    }

    private var shownSymbol: String {
        switch shown {
        case .category(let category): Self.symbol(for: category)
        // The empty state wants a symbol; a logo shows as a folder there.
        case .custom(let name):
            customCategory(named: name).map { MediaCategoryIcon.logoAsset($0.icon) == nil ? $0.icon : "folder" } ?? "folder"
        case .all: "photo.on.rectangle.angled"
        }
    }

    private var emptyInvite: String {
        switch shown {
        case .all: "Drop videos, images or music here, or use Import."
        case .category(.worshipBackgrounds): "Drop worship backgrounds here. They loop while they're up. A folder becomes a pack."
        case .category(.countdowns): "Drop countdown videos here. A new plan's countdown is picked from these; a \u{201C}Christmas\u{201D} pack is used December 1–24. A folder becomes a pack."
        case .category(.videos): "Drop videos here. They play once."
        case .category(.sermonSlides): "Drop sermon slide images here. A PDF or Keynote file becomes a presentation."
        case .category(.announcements): "Drop announcement images here. Event artwork from hopejc.org is added here too."
        case .category(.images): "Drop images here."
        case .category(.audio): "Drop music here."
        case .custom: "Drop pictures and videos here, or right-click anything in the library › Move to."
        }
    }

    @ViewBuilder
    private func tile(_ entry: LibraryIndex.Entry, packs: [BackgroundPacks.Pack]) -> some View {
        let order = picked.firstIndex(of: entry.id)
        let base = MediaLibraryTile(
            model: model, entry: entry,
            hover: hover, selector: picking == nil ? selector : nil,
            picked: order != nil)
        .overlay(alignment: .topLeading) {
            if let order, picked.count > 1 {
                Text("\(order + 1)")
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(minWidth: 18, minHeight: 18)
                    .background(Circle().fill(Color.accentColor))
                    .padding(5)
            }
        }
        if let picking {
            base
                .onHover { point(at: entry.id, $0) }
                .onTapGesture(count: 2) { picking.add([entry.id]) }
                .onTapGesture {
                    if let order { picked.remove(at: order) } else { picked.append(entry.id) }
                }
        } else {
            base
                .onTapGesture {
                    searching = false
                    if !runOnly { selector.click(entry.id) }
                }
                // A double-click puts it up full screen on every screen
                // (ServiceControls.takeOver). Presenting, so Run-Only too.
                .simultaneousGesture(TapGesture(count: 2).onEnded { takeOver(entry) })
                // Dropped on the plan or a slide it changes them, so not in
                // Run-Only. A tile in the selection brings the rest along.
                .modifier(MediaBinDrag(runOnly: runOnly, model: model, selector: selector, id: entry.id))
                // Pointing at a file shows a trash button for it (the same
                // Delete… as its right-click menu, which asks first) and a
                // check to select it with. After the click and the drag, so
                // a press on either is never one of those.
                .overlay(alignment: .top) {
                    if !runOnly {
                        MediaBinTileButtons(hover: hover, selector: selector, id: entry.id, name: entry.name) {
                            requestDelete(selector.targets(of: entry.id))
                        }
                    }
                }
                .onHover { point(at: entry.id, $0) }
                .contextMenu {
                    MediaBinMenu {
                        let targets = runOnly ? [entry.id] : selector.targets(of: entry.id)
                        if targets.count > 1 {
                            groupMenu(targets, packs: packs)
                        } else {
                            menu(entry, packs: packs)
                        }
                    }
                }
        }
    }

    private func point(at id: String, _ inside: Bool) {
        if inside {
            hover.hoveredID = id
        } else if hover.hoveredID == id {
            hover.hoveredID = nil
        }
    }

    // MARK: Right-click

    /// On a tile that's one of several selected: what applies to all of them.
    @ViewBuilder
    private func groupMenu(_ ids: [String], packs: [BackgroundPacks.Pack]) -> some View {
        let entries = ids.compactMap(model.indexEntry)
        Button("Add \(ids.count) to Plan") { model.addToCurrentService(entries) }
            .disabled(model.currentServiceID == nil || ids.count > MediaDrag.most)
        Divider()
        Menu("Move \(ids.count) to") { moveMenu(entries, packs: packs) }
        Button("Show in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting(entries.compactMap { model.fileURL(of: $0) })
        }
        Divider()
        Button("Delete \(ids.count) Items…", role: .destructive) { requestDelete(ids) }
    }

    /// The categories several tiles can move to at once. Music stays in Audio.
    @ViewBuilder
    private func moveMenu(_ entries: [LibraryIndex.Entry], packs: [BackgroundPacks.Pack]) -> some View {
        let media = entries.filter { $0.kind == .media }
        let current = Set(media.map { MediaLibraryCategory.containing(folder: $0.subkind) })
        ForEach(MediaLibraryCategory.allCases.filter { $0 != .audio }) { category in
            Button(category.title) {
                model.moveToFolder(
                    media.filter { MediaLibraryCategory.containing(folder: $0.subkind) != category }, folder: category.folder)
            }
            .disabled(media.isEmpty || current == [category])
        }
        let churchCategories = model.mediaCategories
        if !churchCategories.isEmpty {
            Divider()
            ForEach(churchCategories, id: \.name) { category in
                Button(category.name) { model.moveToFolder(media, folder: category.name) }
                    .disabled(media.isEmpty)
            }
        }
        if let category = packCategory, !media.isEmpty, current == [category] {
            Divider()
            packMenu(forAll: media, packs: packs)
        }
    }

    @ViewBuilder
    private func menu(_ entry: LibraryIndex.Entry, packs: [BackgroundPacks.Pack]) -> some View {
        let item = entry.kind == .media ? model.media(entry.id) : nil
        if !runOnly {
            Button("Add to Plan") { model.addToCurrentService(entry) }
                .disabled(model.currentServiceID == nil)
            if let item, item.libraryCategory == .worshipBackgrounds || item.mediaKind == .image {
                let target = SlideEditorRegistry.shared.backgroundTarget
                Button("Use as Background") { target?.setBackground(mediaID: entry.id) }
                    .disabled(target == nil)
                    .help(target == nil ? "Open a slide in Edit first" : "Puts it behind the slide being edited")
            }
            if item?.mediaKind == .video {
                Divider()
                WhenItEndsMenu(model: model, mediaID: entry.id)
                Button("Check Audio Level") {
                    Task { await model.checkAudioLevels([entry.id], ask: true) }
                }
                if case .category(let category) = shown {
                    Button("Check Audio Levels in \(category.title)") {
                        let ids = model.entries(in: .media)
                            .filter { MediaLibraryCategory.containing(folder: $0.subkind) == category }.map(\.id)
                        Task { await model.checkAudioLevels(ids, ask: true) }
                    }
                }
            }
            Divider()
            if item != nil {
                Button("Media Settings…") { settingsTarget = MediaSettingsTarget(id: entry.id) }
            }
            Button("Rename…") {
                renameText = entry.name
                renameTarget = entry
            }
            if entry.kind == .media {
                let current = MediaLibraryCategory.containing(folder: entry.subkind)
                Menu("Move to") {
                    ForEach(MediaLibraryCategory.allCases.filter { $0 != .audio }) { category in
                        Button(category.title) { model.moveToFolder(entry, folder: category.folder) }
                            .disabled(category == current)
                    }
                    let churchCategories = model.mediaCategories
                    if !churchCategories.isEmpty {
                        Divider()
                        let currentCustom = MediaCategories.containing(folder: entry.subkind, in: churchCategories)
                        ForEach(churchCategories, id: \.name) { category in
                            Button(category.name) { model.moveToFolder(entry, folder: category.name) }
                                .disabled(currentCustom?.name == category.name)
                        }
                    }
                }
                if let current, BackgroundPacks.holdsPacks(current), current == (packCategory ?? .worshipBackgrounds) {
                    packMenu(for: entry, packs: packs)
                }
                if let folder = BackgroundPacks.packFolder(ofFolder: entry.subkind) {
                    Button("Use as Pack Thumbnail") { model.setPackCover(entry.id, forPackFolder: folder) }
                }
            }
        }
        Button("Show in Finder") {
            if let url = model.fileURL(of: entry) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
        if !runOnly {
            Divider()
            Button("Delete…", role: .destructive) { requestDelete([entry.id]) }
        }
    }

    private func takeOver(_ entry: LibraryIndex.Entry) {
        // Two quick ⌘-clicks or ⇧-clicks are choosing tiles, not presenting.
        guard MediaBinSelector.keys.isDisjoint(with: [.command, .shift]) else { return }
        guard entry.kind == .media, let item = model.media(entry.id) else { return }
        ServiceControls.current?.takeOver(mediaItem: item)
    }

    private func requestDelete(_ ids: [String]) {
        let entries = ids.compactMap(model.indexEntry)
        guard !runOnly, !entries.isEmpty, selector.asking.isEmpty else { return }
        let media = Set(entries.filter { $0.kind == .media }.map(\.id))
        selector.asking = Set(entries.map(\.id))
        Task {
            defer { selector.asking = [] }
            deleteUsedCount = media.isEmpty ? 0 : await model.mediaReferenceDocumentCount(of: media)
            deleteTargets = entries
        }
    }

    // MARK: Filing and importing

    /// Tiles dropped on a category move there; Audio holds only music.
    /// Dropped on Worship Backgrounds in the side list they leave their pack;
    /// dropped on an open pack's grid they join the pack. Let go over the
    /// grid they came from, they stay where they are.
    private func file(_ payload: String, into row: Shown, pack: String? = nil, leavesPack: Bool = true) -> Bool {
        let entries = MediaDrag.ids(in: payload).compactMap(model.indexEntry).filter { $0.kind == .media }
        if case .custom(let name) = row {
            guard let category = customCategory(named: name) else { return false }
            let moving = entries.filter { MediaCategories.containing(folder: $0.subkind, in: [category]) == nil }
            guard !moving.isEmpty else { return false }
            model.moveToFolder(moving, folder: category.name)
            return true
        }
        guard case .category(let category) = row, let folder = category.folder else { return false }
        let moving = entries.filter { entry in
            guard MediaLibraryCategory.containing(folder: entry.subkind) == category else { return true }
            let from = BackgroundPacks.pack(ofFolder: entry.subkind)
            return BackgroundPacks.holdsPacks(category)
                && from?.lowercased() != pack?.lowercased() && (pack != nil || leavesPack)
        }
        guard !moving.isEmpty else { return false }
        if BackgroundPacks.holdsPacks(category) {
            model.moveToPack(moving, pack: pack, in: category)
        } else {
            model.moveToFolder(moving, folder: folder)
        }
        return true
    }

    /// Files dropped on a category are filed there. Dropped on All Media,
    /// each goes where it belongs: videos to Videos, pictures to Images,
    /// music to Audio. PDFs and Keynote decks become presentations, as they
    /// do anywhere else.
    ///
    /// On Worship Backgrounds each Finder folder becomes a pack named after
    /// it; with a pack open, what's dropped on the grid goes into the pack.
    private func importFiles(_ urls: [URL], into row: Shown, pack: String? = nil) async {
        switch row {
        case .category(let category) where BackgroundPacks.holdsPacks(category):
            if let pack {
                await model.importIntoPack(urls, pack: pack, in: category)
                return
            }
            let split = BackgroundPackImport.split(urls)
            if !split.files.isEmpty {
                await model.importFiles(split.files, placement: Self.placement(category))
            }
            if !split.folders.isEmpty {
                await model.importBackgroundPacks(split.folders, in: category)
            }
        case .category(let category):
            await model.importFiles(urls, placement: Self.placement(category))
        case .custom(let name):
            await model.importFiles(urls, placement: Self.placement(folder: customCategory(named: name)?.name ?? name))
        case .all:
            var byCategory: [MediaLibraryCategory?: [URL]] = [:]
            for url in urls {
                byCategory[MediaLibraryCategory.forImportedFile(url), default: []].append(url)
            }
            for (category, files) in byCategory {
                if let category {
                    await model.importFiles(files, placement: Self.placement(category))
                } else {
                    await model.importFiles(files)
                }
            }
        }
    }

    private static func placement(_ category: MediaLibraryCategory) -> LibraryHome.Placement {
        // Music isn't filed under a media folder: an empty path leaves it
        // where imports usually land.
        placement(folder: category.folder ?? "")
    }

    private static func placement(folder: String) -> LibraryHome.Placement {
        .drive(viewing: LibraryHome.Viewed(kind: .media, area: .team, path: folder))
    }

    private func presentImportPanel(pack: String?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.image, .movie, .video, .audio, .pdf]
            + [UTType(filenameExtension: "key")].compactMap { $0 }
        let target = shown
        panel.begin { response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { @MainActor in await importFiles(urls, into: target, pack: pack) }
        }
    }
}

/// What the Media Library does when it's picking media for new slides.
struct MediaLibraryPicking {
    /// The picked media ids, in the order they were picked.
    let add: ([String]) -> Void
    let cancel: () -> Void
}

/// A pack's tile: four of its backgrounds in a grid, or the first one when
/// it has fewer, with how many it holds.
private struct BackgroundPackTile: View {
    let model: AppModel
    let pack: BackgroundPacks.Pack
    /// The thumbnail chosen for the pack, shown whole in place of four of
    /// its own.
    var coverID: String?
    let targeted: Bool

    var body: some View {
        let shown = Array(pack.memberIDs.prefix(4))
        VStack(alignment: .leading, spacing: 5) {
            ZStack {
                Color.black
                if let coverID {
                    poster(coverID)
                } else if shown.count == 4 {
                    Grid(horizontalSpacing: 1, verticalSpacing: 1) {
                        GridRow {
                            poster(shown[0])
                            poster(shown[1])
                        }
                        GridRow {
                            poster(shown[2])
                            poster(shown[3])
                        }
                    }
                } else if let first = shown.first {
                    poster(first)
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle.standard(CornerStandard.element))
            .overlay(alignment: .bottomTrailing) {
                Label("\(pack.memberIDs.count)", systemImage: "square.stack.fill")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(5)
            }
            .overlay {
                RoundedRectangle.standard(CornerStandard.element)
                    .strokeBorder(
                        targeted ? Color.accentColor : Color(nsColor: .separatorColor).opacity(0.4),
                        lineWidth: targeted ? 2 : 1)
            }
            HStack(spacing: 6) {
                if let emoji = BackgroundPacks.leadingEmoji(of: pack.name) {
                    Text(emoji)
                        .font(.callout)
                } else {
                    Image(systemName: "folder")
                        .foregroundStyle(.secondary)
                }
                Text(BackgroundPacks.displayName(of: pack.name))
                    .font(.callout)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text("\(pack.memberIDs.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .help("Pack of \(pack.memberIDs.count). Click to open, drag onto another pack to put it inside, right-click for its thumbnail.")
    }

    private func poster(_ id: String) -> some View {
        Color.black
            .overlay { PosterImage(model: model, mediaId: id) }
            .clipped()
    }
}

/// One tile: the poster (a muted preview while the pointer rests on a
/// video), the name, the length, and a loop badge on what loops.
private struct MediaLibraryTile: View {
    let model: AppModel
    let entry: LibraryIndex.Entry
    let hover: MediaBinHover
    /// Nil while the bin picks pictures for slides, which marks its own.
    let selector: MediaBinSelector?
    let picked: Bool

    var body: some View {
        let selected = selector?.isSelected(entry.id) ?? picked
        let previewing = hover.previewID == entry.id
        let item = entry.kind == .media ? model.media(entry.id) : nil
        VStack(alignment: .leading, spacing: 5) {
            ZStack {
                Color.black
                if let item {
                    PosterImage(model: model, mediaId: item.id)
                    if previewing, item.mediaKind == .video, !model.isMediaFileMissing(item),
                       let url = model.blobs?.url(forHash: item.fileHash) {
                        MediaHoverPreview(url: url)
                            .transition(.opacity)
                    }
                } else {
                    Image(systemName: "music.note")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.secondary)
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle.standard(CornerStandard.element))
            // A video with no sound: red, bottom right, so a silent
            // countdown is seen before it's played.
            .overlay(alignment: .bottomTrailing) {
                if let item, item.mediaKind == .video, model.isSilent(item) {
                    Image(systemName: "speaker.slash.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(4)
                        .background(Color.red.opacity(0.85), in: Circle())
                        .padding(5)
                        .help("No sound")
                }
            }
            // Bottom left: the top right corner is the trash button's, which
            // sat on top of this and was hard to hit.
            .overlay(alignment: .bottomLeading) {
                if item?.playsLooping == true {
                    Image(systemName: "repeat")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(4)
                        .background(.black.opacity(0.55), in: Circle())
                        .padding(5)
                        .help("Loops")
                }
            }
            .overlay {
                RoundedRectangle.standard(CornerStandard.element)
                    .strokeBorder(
                        selected ? Color.accentColor : Color(nsColor: .separatorColor).opacity(0.4),
                        lineWidth: selected ? 3 : 1)
            }
            HStack(spacing: 6) {
                Text(entry.name)
                    .font(.callout)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let length = Self.length(item?.durationSeconds ?? model.audio(entry.id)?.durationSeconds) {
                    Text(length)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.15), value: previewing)
    }

    static func length(_ seconds: Double?) -> String? {
        guard let seconds, seconds.isFinite, seconds > 0 else { return nil }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let rest = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, rest)
            : String(format: "%d:%02d", minutes, rest)
    }
}

/// A muted, looping preview for the one tile under the pointer. Decoded
/// small and torn down the moment the pointer leaves, so the grid costs
/// nothing while nobody's pointing at it.
private struct MediaHoverPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> PreviewView {
        PreviewView(url: url)
    }

    func updateNSView(_ view: PreviewView, context: Context) {}

    static func dismantleNSView(_ view: PreviewView, coordinator: ()) {
        view.stop()
    }

    final class PreviewView: NSView {
        private let player = AVQueuePlayer()
        private var looper: AVPlayerLooper?

        init(url: URL) {
            super.init(frame: .zero)
            let item = AVPlayerItem(url: url)
            item.preferredMaximumResolution = CGSize(width: 640, height: 360)
            player.isMuted = true
            player.preventsDisplaySleepDuringVideoPlayback = false
            looper = AVPlayerLooper(player: player, templateItem: item)
            let layer = AVPlayerLayer(player: player)
            layer.videoGravity = .resizeAspectFill
            self.layer = layer
            wantsLayer = true
            player.play()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        func stop() {
            player.pause()
            looper?.disableLooping()
            looper = nil
            player.removeAllItems()
        }
    }
}

/// Files or a library tile dropped on the Media Library. Read from the drag
/// pasteboard as the slide lists do, so a tile's id and Finder's files both
/// arrive whole.
private struct MediaLibraryDropDelegate: DropDelegate {
    let enabled: Bool
    let targeted: (Bool) -> Void
    let files: ([URL]) -> Void
    let entryID: (String) -> Bool

    func validateDrop(info: DropInfo) -> Bool {
        enabled && info.hasItemsConforming(to: [.fileURL, .plainText])
    }

    func dropEntered(info: DropInfo) { targeted(true) }
    func dropExited(info: DropInfo) { targeted(false) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .copy)
    }

    func performDrop(info: DropInfo) -> Bool {
        targeted(false)
        let pasteboard = NSPasteboard(name: .drag)
        let urls = (pasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !urls.isEmpty {
            files(urls)
            return true
        }
        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            return entryID(text)
        }
        return false
    }
}


/// The media bin's pointer: which tile it rests on, and which one plays a
/// preview. Its own object so a pointer move re-runs the tiles that read it,
/// not the bin.
@MainActor @Observable final class MediaBinHover {
    var hoveredID: String?
    var previewID: String?
}

/// A preview starts only once the pointer rests on a tile, so sweeping
/// across the grid never opens a video.
private struct MediaBinPreviewDelay: ViewModifier {
    let hover: MediaBinHover

    func body(content: Content) -> some View {
        content.task(id: hover.hoveredID) {
            hover.previewID = nil
            guard let id = hover.hoveredID else { return }
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { hover.previewID = id }
        }
    }
}

/// Dragging a tile takes the whole selection when the tile is in it.
private struct MediaBinDrag: ViewModifier {
    let runOnly: Bool
    let model: AppModel
    let selector: MediaBinSelector
    let id: String

    func body(content: Content) -> some View {
        // Read here, not as the drag starts: a view keeps what its first drag
        // carried until its body runs again, so a tile dragged alone and then
        // with others would still bring only itself.
        content.draggablePayload(runOnly ? nil : selector.dragPayload(of: id)) {
            MediaBinDragPreview(model: model, selector: selector, id: id)
        }
    }
}
