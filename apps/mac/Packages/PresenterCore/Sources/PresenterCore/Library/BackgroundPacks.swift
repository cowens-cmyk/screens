import Foundation
import UniformTypeIdentifiers

/// Packs in Worship Backgrounds: a set of related backgrounds (a "Blossom"
/// pack of ten motion loops) kept together. A pack is a folder inside the
/// Worship Backgrounds folder, nothing more, so every other Mac and the
/// browser editor already see it as the folder it is, a background in a pack
/// is still a worship background (it loops, it's offered as a background),
/// and moving one in or out of a pack is an ordinary refile.
///
/// The media bin shows packs one level deep. A folder made by hand deeper
/// inside a pack ("Christmas/2024") belongs to the pack it sits under, and a
/// pack dropped on another goes inside it that way.
///
/// Countdowns has packs too ("Christmas"), made and used the same way.
public enum BackgroundPacks {
    /// The folder packs live in.
    public static var categoryFolder: String { MediaLibraryCategory.worshipBackgrounds.folder ?? "Worship Backgrounds" }

    /// The categories that hold packs.
    public static let categories: [MediaLibraryCategory] = [.worshipBackgrounds, .countdowns]

    public static func holdsPacks(_ category: MediaLibraryCategory?) -> Bool {
        category.map(categories.contains) ?? false
    }

    /// A pack and the backgrounds in it, in the order they were given.
    public struct Pack: Equatable, Sendable, Identifiable {
        public var name: String
        public var memberIDs: [String]

        public var id: String { BackgroundPacks.key(name) }

        public init(name: String, memberIDs: [String]) {
            self.name = name
            self.memberIDs = memberIDs
        }
    }

    public struct Grouped: Equatable, Sendable {
        /// By name, as Finder sorts them ("Pack 2" before "Pack 10").
        public var packs: [Pack]
        /// Backgrounds in no pack, in the order they were given.
        public var loose: [String]

        /// The pack of this name, matched without regard to case.
        public func pack(named name: String) -> Pack? {
            packs.first { $0.id == BackgroundPacks.key(name) }
        }
    }

    /// The pack a media folder path is in: the folder right under Worship
    /// Backgrounds (or Countdowns). Nil at the top of the category and
    /// outside it.
    public static func pack(ofFolder path: String?) -> String? {
        guard let path, holdsPacks(MediaLibraryCategory.containing(folder: path)) else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        return parts.count > 1 ? String(parts[1]) : nil
    }

    /// Splits worship backgrounds into packs and the ones in no pack. Pack
    /// names match without regard to case, as Finder's do, so a pack made
    /// "Blossom" on one Mac and "blossom" by hand on another is one pack,
    /// shown by the name most of its backgrounds carry.
    public static func group<Item>(
        _ items: [Item], id: (Item) -> String, folder: (Item) -> String?
    ) -> Grouped {
        var order: [String] = []
        var members: [String: [String]] = [:]
        var spellings: [String: [String: Int]] = [:]
        var loose: [String] = []
        for item in items {
            guard let name = pack(ofFolder: folder(item)) else {
                loose.append(id(item))
                continue
            }
            let key = key(name)
            if members[key] == nil { order.append(key) }
            members[key, default: []].append(id(item))
            spellings[key, default: [:]][name, default: 0] += 1
        }
        let packs = order.map { key -> Pack in
            let counts = spellings[key] ?? [:]
            let name = counts.max { a, b in a.value != b.value ? a.value < b.value : a.key > b.key }?.key ?? key
            return Pack(name: name, memberIDs: members[key] ?? [])
        }
        return Grouped(
            packs: packs.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
            loose: loose)
    }

    /// Where a background goes when it's put in a pack, or taken out of one
    /// (nil): the pack's folder, or the top of the category.
    public static func folder(forPack name: String?, in category: MediaLibraryCategory = .worshipBackgrounds) -> String {
        let top = category.folder ?? categoryFolder
        guard let name, let clean = cleanName(name) else { return top }
        return top + "/" + clean
    }

    /// The pack's own folder, as its members' paths spell it.
    public static func packFolder(ofFolder path: String?) -> String? {
        guard let path, pack(ofFolder: path) != nil else { return nil }
        return path.split(separator: "/", omittingEmptySubsequences: true).prefix(2).joined(separator: "/")
    }

    /// A background's folder once its pack is renamed: the pack's part of
    /// the path changes and any folder made inside the pack stays.
    public static func renamed(folder path: String?, to name: String) -> String {
        let category = MediaLibraryCategory.containing(folder: path) ?? .worshipBackgrounds
        let parts = (path ?? "").split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        return ([folder(forPack: name, in: category)] + parts.dropFirst(2)).joined(separator: "/")
    }

    /// A background's folder once its pack is dropped on another pack: it
    /// goes inside that pack under its old pack's name, with any folder made
    /// inside kept ("Gold Nebula/Slow" → "Christmas/Gold Nebula/Slow"), so
    /// the set stays together on disk. Nil when the background isn't in a
    /// pack, or the two are the same pack.
    public static func nested(folder path: String?, into target: String, in category: MediaLibraryCategory) -> String? {
        guard let from = pack(ofFolder: path), let clean = cleanName(target), key(from) != key(clean) else { return nil }
        let parts = (path ?? "").split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        return ([folder(forPack: clean, in: category), from] + parts.dropFirst(2)).joined(separator: "/")
    }

    /// The drag payload of a pack's tile, so a pack can be dropped on
    /// another: "mxpack:" and its folder.
    public static let dragPrefix = "mxpack:"

    public static func dragPayload(forPackFolder folder: String) -> String { dragPrefix + folder }

    /// The pack folder a drag payload carries; nil for anything else (a
    /// media id, text).
    public static func packFolder(fromDrag payload: String) -> String? {
        guard payload.hasPrefix(dragPrefix) else { return nil }
        let folder = String(payload.dropFirst(dragPrefix.count))
        return pack(ofFolder: folder) == nil ? nil : folder
    }

    /// The emoji a pack's name starts with ("🎄 Christmas"), shown in place
    /// of the folder symbol; nil when it starts with a letter or digit.
    public static func leadingEmoji(of name: String) -> String? {
        guard let first = name.trimmingCharacters(in: .whitespaces).first,
              first.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value > 0x238C) })
        else { return nil }
        return String(first)
    }

    /// The name shown under the tile: without a leading emoji, which is
    /// drawn in place of the folder symbol.
    public static func displayName(of name: String) -> String {
        guard leadingEmoji(of: name) != nil else { return name }
        let rest = name.trimmingCharacters(in: .whitespaces).dropFirst().trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? name : rest
    }

    /// A name a pack can have: trimmed, and with no slash, since a slash
    /// would make a folder inside the pack. Finder writes a slash typed in a
    /// folder's name as a colon on disk, so both become a dash. Nil when
    /// nothing is left.
    public static func cleanName(_ raw: String) -> String? {
        let cleaned = raw
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// The pack a dropped Finder folder fills: named after the folder, or
    /// the pack already of that name, so dropping the same folder again
    /// adds to it rather than making a second one.
    public static func packName(forFolderNamed raw: String, existing: [String]) -> String? {
        guard let clean = cleanName(raw) else { return nil }
        return existing.first { key($0) == key(clean) } ?? clean
    }

    static func key(_ name: String) -> String {
        name.lowercased()
    }
}

/// Which files a Finder folder dropped on Worship Backgrounds brings in.
/// Read off the main thread: a folder can be large or on a slow drive.
public enum BackgroundPackImport {
    /// A folder to make a pack from. A package (a Keynote deck, a Photos
    /// library) looks like a folder to the file system but is a single
    /// document to the person dragging it, so it isn't one.
    public static func isPackFolder(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return values?.isDirectory == true && values?.isPackage != true
    }

    /// Splits a drop into folders that become packs and everything else,
    /// which is imported the way it always has been.
    public static func split(_ urls: [URL]) -> (folders: [URL], files: [URL]) {
        var folders: [URL] = []
        var files: [URL] = []
        for url in urls {
            if isPackFolder(url) { folders.append(url) } else { files.append(url) }
        }
        return (folders, files)
    }

    /// A picture or a video: the two things a background can be. Music,
    /// PDFs, project files and the rest stay behind.
    public static func isBackgroundFile(_ url: URL) -> Bool {
        guard !url.lastPathComponent.hasPrefix("."),
              let type = UTType(filenameExtension: url.pathExtension)
        else { return false }
        return type.conforms(to: .image) || type.conforms(to: .movie) || type.conforms(to: .video)
    }

    /// What a drop on a pack brings in: the pictures and videos dropped, and
    /// those in any folder dropped, in the order given.
    public static func files(in urls: [URL]) -> [URL] {
        urls.flatMap { url in
            isPackFolder(url) ? files(inFolder: url) : isBackgroundFile(url) ? [url] : []
        }
    }

    /// Every picture and video in the folder and the folders inside it,
    /// leaving out hidden files, the insides of packages and the
    /// "__MACOSX" folder a zip from a Windows or web download leaves
    /// behind. In the order Finder lists them by name.
    public static func files(inFolder root: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        guard let walk = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }
        let base = root.standardizedFileURL.path
        var found: [(relative: String, url: URL)] = []
        for case let url as URL in walk {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                if url.lastPathComponent == "__MACOSX" { walk.skipDescendants() }
                continue
            }
            guard isBackgroundFile(url) else { continue }
            let path = url.standardizedFileURL.path
            let relative = path.hasPrefix(base) ? String(path.dropFirst(base.count)) : url.lastPathComponent
            found.append((relative, url))
        }
        return found
            .sorted { $0.relative.localizedStandardCompare($1.relative) == .orderedAscending }
            .map(\.url)
    }
}

/// A pack's own thumbnail: a picture or video chosen for it, shown whole on
/// its tile in place of the four it holds. Kept in the church-wide settings
/// by the pack's folder, so every Mac shows the same one.
public enum PackCovers {
    /// The chosen thumbnail of the pack in this folder, if any.
    public static func cover(forPackFolder folder: String, in covers: [PackCover]?) -> String? {
        covers?.first { $0.folder.caseInsensitiveCompare(folder) == .orderedSame }?.mediaId
    }

    /// The list with this pack's thumbnail set, or taken away (nil).
    public static func setting(_ mediaID: String?, forPackFolder folder: String, in covers: [PackCover]?) -> [PackCover] {
        var list = (covers ?? []).filter { $0.folder.caseInsensitiveCompare(folder) != .orderedSame }
        if let mediaID, !mediaID.isEmpty { list.append(PackCover(folder: folder, mediaId: mediaID)) }
        return list
    }

    /// The list once a pack's folder is renamed (or the pack goes inside
    /// another, which takes its thumbnail away).
    public static func moving(packFolder old: String, to new: String?, in covers: [PackCover]?) -> [PackCover] {
        guard let mediaID = cover(forPackFolder: old, in: covers) else { return covers ?? [] }
        let rest = setting(nil, forPackFolder: old, in: covers)
        guard let new else { return rest }
        return setting(mediaID, forPackFolder: new, in: rest)
    }
}
