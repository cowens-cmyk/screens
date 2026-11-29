import AppKit
import CoreText
import Foundation
import PresenterCore

/// New Sermon Series › From Design Files…: a series theme built straight
/// from a design system's files (a background and lower-third bar for each
/// slide type, the series fonts, its color tokens), with every message
/// design three ways: LED wall, livestream lower third, side TVs
/// (SermonDesignSystemTheme). One folder or several (backgrounds in one,
/// fonts and tokens in another) may be picked.
@MainActor
enum DesignFilesSeries {

    struct NoBackgrounds: LocalizedError {
        var errorDescription: String? {
            "No slide backgrounds found. Name them with the slide type, like A-Scripture-Background.jpg, B-Point-Background.jpg and D-Scripture-Lower-Third.png."
        }
    }

    /// Every file under the picked folders (and the picked files), a few
    /// folders deep and at most a few hundred, so a stray pick of a big
    /// folder stays quick.
    nonisolated static func files(in picked: [URL]) -> [URL] {
        var found: [URL] = []
        let manager = FileManager.default
        for url in picked {
            var isFolder: ObjCBool = false
            guard manager.fileExists(atPath: url.path, isDirectory: &isFolder) else { continue }
            guard isFolder.boolValue else { found.append(url); continue }
            let base = url.standardizedFileURL.pathComponents.count
            let walker = manager.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey],
                                            options: [.skipsHiddenFiles, .skipsPackageDescendants])
            while let next = walker?.nextObject() as? URL, found.count < 400 {
                if next.standardizedFileURL.pathComponents.count - base > 4 { walker?.skipDescendants(); continue }
                if (try? next.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { found.append(next) }
            }
        }
        return found
    }

    static func looksLikeDesignFiles(_ picked: [URL]) -> Bool {
        SermonDesignFolder.looksLikeDesignFiles(files(in: picked).map(\.path))
    }

    /// Builds and saves the series theme; returns its id.
    static func create(from picked: [URL], name: String, model: AppModel) async throws -> String {
        let all = await Task.detached { files(in: picked) }.value
        let picks = SermonDesignFolder.pick(all.map(\.path))
        guard picks.isUsable else { throw NoBackgrounds() }

        // Fonts: installed for this Mac when missing, and usable at once.
        let fontFiles = all.filter { SermonDesignFolder.fontExtensions.contains($0.pathExtension.lowercased()) }
        var postScriptNames: [String] = []
        for file in fontFiles {
            let descriptors = (CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor]) ?? []
            let names = descriptors.compactMap { CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String }
            postScriptNames += names
            if names.contains(where: { NSFont(name: $0, size: 12) == nil }) {
                install(file)
                CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
            }
        }
        let fonts = SermonDesignFolder.fonts(postScriptNames)

        // Colors from the design system's tokens, else Hope's navy and gold.
        let css = all.filter { $0.pathExtension.lowercased() == "css" }
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        let colors = SermonDesignFolder.colors(css: css)

        func imported(_ path: String?) async -> String? {
            guard let path else { return nil }
            return await model.importFiles([URL(fileURLWithPath: path)]).first
        }
        var files = SermonDesignFiles(name: name)
        files.scriptureBackground = await imported(picks.scriptureBackground)
        files.pointBackground = await imported(picks.pointBackground)
        files.pointScriptureBackground = await imported(picks.pointScriptureBackground)
        files.scriptureBar = await imported(picks.scriptureBar)
        files.pointBar = await imported(picks.pointBar)
        files.pointScriptureBar = await imported(picks.pointScriptureBar)
        // A missing slide type takes another's background.
        files.pointBackground = files.pointBackground ?? files.scriptureBackground ?? files.pointScriptureBackground
        files.scriptureBackground = files.scriptureBackground ?? files.pointBackground
        files.pointScriptureBackground = files.pointScriptureBackground ?? files.pointBackground
        files.pointBar = files.pointBar ?? files.scriptureBar
        files.scriptureBar = files.scriptureBar ?? files.pointBar
        files.pointScriptureBar = files.pointScriptureBar ?? files.scriptureBar
        if let fonts {
            files.headingFont = fonts.heading
            files.boldFont = fonts.bold
            files.bodyFont = fonts.body
        }
        if let text = colors.text { files.textColor = text }
        if let accent = colors.accent { files.accentColor = accent }

        let theme = SermonDesignSystemTheme.make(files)
        _ = try await model.createInDrive(theme).value
        DiagnosticsStore.shared.note(
            "series.designFiles",
            detail: "\(name): \(all.count) files, fonts \(fonts.map { "\($0.heading)/\($0.bold)/\($0.body)" } ?? "default")")
        return theme.id
    }

    /// The Hope Church message theme (HopeChurchTheme), from the art that
    /// comes with Screens. Made once: asked again, the one in the library
    /// is used, taking this version's art in place when it was made with
    /// older art (so messages using it keep it).
    static func hopeChurch(model: AppModel) async throws -> String {
        if let entry = model.entries(of: .theme).first(where: { $0.name == HopeChurchTheme.name }) {
            await model.themesFilled([entry.id])
            if let theme = model.theme(entry.id), HopeChurchTheme.isHope(theme) {
                let wall = HopeChurchTheme.art(in: theme).wallBackground.flatMap { model.media($0) }
                if let wall, HopeChurchTheme.isCurrentArt(wall.name) || HopeChurchTheme.isCurrentArt(wall.fileName) {
                    return entry.id
                }
                let art = try await importHopeArt(model: model)
                model.updateTheme(entry.id) { $0 = HopeChurchTheme.replacingArt(in: $0, with: art) }
                DiagnosticsStore.shared.note("series.hopeChurch", detail: "new art \(entry.id)")
                return entry.id
            }
        }
        let theme = HopeChurchTheme.make(try await importHopeArt(model: model))
        _ = try await model.createInDrive(theme).value
        DiagnosticsStore.shared.note("series.hopeChurch", detail: theme.id)
        return theme.id
    }

    private static func importHopeArt(model: AppModel) async throws -> HopeChurchTheme.Art {
        let urls = HopeChurchTheme.artFiles.compactMap { file in
            Bundle.main.url(forResource: (file as NSString).deletingPathExtension, withExtension: (file as NSString).pathExtension)
        }
        guard urls.count == HopeChurchTheme.artFiles.count else { throw MissingArt() }
        var ids: [String] = []
        for url in urls {
            guard let id = await model.importFiles([url]).first else { throw MissingArt() }
            ids.append(id)
        }
        return HopeChurchTheme.Art(wallBackground: ids[0], sideTVBackground: ids[1], scriptureBar: ids[2], pointBar: ids[3])
    }

    struct MissingArt: LocalizedError {
        var errorDescription: String? { "The Hope Church art couldn't be added to the library." }
    }

    /// Copies a font into ~/Library/Fonts so it's there after a restart.
    private static func install(_ font: URL) {
        let manager = FileManager.default
        guard let folder = manager.urls(for: .libraryDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Fonts", isDirectory: true) else { return }
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(font.lastPathComponent)
        if !manager.fileExists(atPath: target.path) { try? manager.copyItem(at: font, to: target) }
    }

    /// The folder picker for From Design Files….
    static func choose() -> [URL] {
        let panel = NSOpenPanel()
        panel.message = "Pick the series' design files: the folder with its backgrounds and lower thirds, and the one with its fonts if they're separate."
        panel.prompt = "Use These"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        return panel.runModal() == .OK ? panel.urls : []
    }
}
