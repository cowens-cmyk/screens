import Foundation
import PresenterCore

/// Packs in the media bin's Worship Backgrounds (see BackgroundPacks): what
/// the bin asks of the library to show, fill, rename and empty them. A pack
/// is a folder inside Worship Backgrounds, so each change here is a refile of
/// the backgrounds in it and syncs like any other move between folders.
extension AppModel {
    /// The worship backgrounds, split into packs and the ones in no pack,
    /// each pack's by name so its tile shows the same four every time.
    func backgroundPacks(
        _ entries: [LibraryIndex.Entry], in category: MediaLibraryCategory = .worshipBackgrounds
    ) -> BackgroundPacks.Grouped {
        BackgroundPacks.group(
            entries
                .filter { MediaLibraryCategory.containing(folder: $0.subkind) == category }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
            id: \.id, folder: \.subkind)
    }

    /// Puts backgrounds in a pack, or at the top of Worship Backgrounds when
    /// `pack` is nil. Media from other categories comes along and becomes a
    /// worship background, as a drop on the category would make it.
    func moveToPack(_ entries: [LibraryIndex.Entry], pack: String?, in category: MediaLibraryCategory = .worshipBackgrounds) {
        let folder = BackgroundPacks.folder(forPack: pack, in: category)
        file(entries.filter { $0.kind == .media && $0.subkind != folder }.compactMap {
            refile($0, folder: folder, area: area($0.kind, $0.id))
        })
    }

    /// Renames a pack by refiling each background in it. Given the name of
    /// another pack, the two become one.
    func renamePack(_ pack: BackgroundPacks.Pack, to name: String) {
        guard let clean = BackgroundPacks.cleanName(name), clean != pack.name else { return }
        let members = pack.memberIDs.compactMap(indexEntry)
        if let old = members.lazy.compactMap({ BackgroundPacks.packFolder(ofFolder: $0.subkind) }).first {
            let new = BackgroundPacks.packFolder(ofFolder: BackgroundPacks.renamed(folder: old, to: clean)) ?? old
            let covers = slideBuilding.packCovers
            if PackCovers.cover(forPackFolder: old, in: covers) != nil {
                updateSlideBuilding { $0.packCovers = PackCovers.moving(packFolder: old, to: new, in: covers) }
            }
        }
        file(members.compactMap {
            refile($0, folder: BackgroundPacks.renamed(folder: $0.subkind, to: clean), area: area($0.kind, $0.id))
        })
    }

    /// Ends a pack. Its backgrounds go back to the top of Worship
    /// Backgrounds, or, with `deletingBackgrounds`, are deleted.
    func deletePack(
        _ pack: BackgroundPacks.Pack, deletingBackgrounds: Bool, in category: MediaLibraryCategory = .worshipBackgrounds
    ) {
        let entries = pack.memberIDs.compactMap(indexEntry)
        if let folder = entries.lazy.compactMap({ BackgroundPacks.packFolder(ofFolder: $0.subkind) }).first {
            setPackCover(nil, forPackFolder: folder)
        }
        if deletingBackgrounds {
            delete(entries)
        } else {
            moveToPack(entries, pack: nil, in: category)
        }
    }

    /// A pack dropped on another goes inside it: each of its backgrounds is
    /// refiled under the other pack, in a folder named for the pack it was
    /// (see BackgroundPacks.nested). Its own thumbnail goes. False when
    /// there's nothing to move.
    @discardableResult
    func nestPack(folder packFolder: String, into target: BackgroundPacks.Pack, in category: MediaLibraryCategory) -> Bool {
        guard MediaLibraryCategory.containing(folder: packFolder) == category else { return false }
        let members = entries(in: .media).filter { BackgroundPacks.packFolder(ofFolder: $0.subkind)?
            .caseInsensitiveCompare(packFolder) == .orderedSame }
        let moves = members.compactMap { entry -> LibraryRefile? in
            guard let folder = BackgroundPacks.nested(folder: entry.subkind, into: target.name, in: category) else { return nil }
            return refile(entry, folder: folder, area: area(entry.kind, entry.id))
        }
        guard !moves.isEmpty else { return false }
        setPackCover(nil, forPackFolder: packFolder)
        file(moves)
        return true
    }

    /// The pack's chosen thumbnail, if any.
    func packCover(forPackFolder folder: String) -> String? {
        PackCovers.cover(forPackFolder: folder, in: slideBuilding.packCovers).flatMap { media($0) == nil ? nil : $0 }
    }

    /// Chooses the pack's thumbnail, or goes back to four of its own (nil).
    func setPackCover(_ mediaID: String?, forPackFolder folder: String) {
        let covers = slideBuilding.packCovers
        guard PackCovers.cover(forPackFolder: folder, in: covers) != mediaID else { return }
        updateSlideBuilding { $0.packCovers = PackCovers.setting(mediaID, forPackFolder: folder, in: covers) }
    }

    /// A picture from the Finder as the pack's thumbnail: imported into
    /// Media › Pack Thumbnails (outside every category, so it never shows up
    /// as a background), then chosen.
    func importPackCover(_ url: URL, forPackFolder folder: String) async {
        let placement = LibraryHome.Placement.drive(
            viewing: LibraryHome.Viewed(kind: .media, area: .team, path: Self.packThumbnailsFolder))
        // The import hands back the new picture's id; the library's list
        // catches up a moment later, so it isn't looked for there.
        if let added = await importFiles([url], placement: placement).first {
            setPackCover(added, forPackFolder: folder)
            return
        }
        // Already in the library (the same file chosen before): that one.
        let name = url.deletingPathExtension().lastPathComponent
        if let existing = entries(in: .media).first(where: {
            $0.name == name && media($0.id)?.mediaKind == .image
        }) {
            setPackCover(existing.id, forPackFolder: folder)
        }
    }

    static let packThumbnailsFolder = "Pack Thumbnails"

    /// Each Finder folder dropped on Worship Backgrounds becomes a pack named
    /// after it, holding every picture and video in it and the folders inside
    /// it. Dropped again, the folder fills the pack it made, adding only the
    /// files the pack doesn't have yet.
    func importBackgroundPacks(_ folders: [URL], in category: MediaLibraryCategory = .worshipBackgrounds) async {
        var notes: [String] = []
        for folder in folders {
            let existing = backgroundPacks(entries(in: .media), in: category).packs.map(\.name)
            guard let name = BackgroundPacks.packName(forFolderNamed: folder.lastPathComponent, existing: existing)
            else { continue }
            notes.append(await fill(pack: name, from: [folder], in: category))
        }
        if !notes.isEmpty { noteImportSummary(notes.joined(separator: " \u{00B7} ")) }
    }

    /// Files or folders dropped on a pack, or on the grid while a pack is
    /// open: their pictures and videos go into that pack.
    func importIntoPack(_ urls: [URL], pack name: String, in category: MediaLibraryCategory = .worshipBackgrounds) async {
        noteImportSummary(await fill(pack: name, from: urls, in: category))
    }

    private func fill(pack name: String, from urls: [URL], in category: MediaLibraryCategory) async -> String {
        let files = await Task.detached(priority: .userInitiated) {
            BackgroundPackImport.files(in: urls)
        }.value
        guard !files.isEmpty else {
            return "No pictures or videos in \(urls.map { "\u{201C}\($0.lastPathComponent)\u{201D}" }.joined(separator: ", "))"
        }
        // The hashes come from the media documents, which may still be
        // loading just after launch.
        await resident.ready([.media])
        let had = backgroundPacks(entries(in: .media), in: category).pack(named: name)?.memberIDs ?? []
        let hashes = Set(had.compactMap { media($0)?.fileHash }.filter { !$0.isEmpty })
        let placement = LibraryHome.Placement.drive(
            viewing: LibraryHome.Viewed(kind: .media, area: .team, path: BackgroundPacks.folder(forPack: name, in: category)))
        await importFiles(files, placement: placement, skippingHashes: hashes)
        return "\u{201C}\(name)\u{201D}: \(lastImportSummary ?? "")"
    }
}
