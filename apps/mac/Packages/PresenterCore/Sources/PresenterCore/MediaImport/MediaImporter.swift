import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor
public struct MediaImporter {
    public struct Result: Sendable, Equatable {
        public enum Outcome: Sendable, Equatable {
            case media(id: String, status: MediaFileStatus)
            case audio(id: String)
            case skipped(reason: String)
            /// The same file is already there; only when the import was
            /// asked to skip what it already has.
            case duplicate
        }
        public let fileURL: URL
        public let outcome: Outcome
    }

    static let playableCodecs: Set<CMVideoCodecType> = [
        kCMVideoCodecType_H264,
        kCMVideoCodecType_HEVC,
        kCMVideoCodecType_HEVCWithAlpha,
        kCMVideoCodecType_AppleProRes422, kCMVideoCodecType_AppleProRes422HQ,
        kCMVideoCodecType_AppleProRes422LT, kCMVideoCodecType_AppleProRes422Proxy,
        kCMVideoCodecType_AppleProRes4444, kCMVideoCodecType_AppleProRes4444XQ,
    ]

    private let client: LibraryClient
    private let blobs: BlobStore

    public init(client: LibraryClient) throws {
        self.client = client
        blobs = try BlobStore(libraryRoot: client.rootURL)
    }

    /// `progress` hears each file as it starts (how many are done, how
    /// many in all, and the file), so a long copy of videos shows where it is.
    ///
    /// Given `skippingHashes`, a picture or video whose contents match one of
    /// them, or one already brought in by this import, comes back as
    /// `.duplicate` instead of making a second item: dropping the same folder
    /// on a background pack twice adds only what's new.
    public func importFiles(
        at urls: [URL], placement: LibraryHome.Placement = .unplaced,
        skippingHashes: Set<String>? = nil,
        progress: ((_ done: Int, _ total: Int, _ file: URL) -> Void)? = nil
    ) async -> [Result] {
        var results: [Result] = []
        var seen = skippingHashes
        let files = expandDirectories(urls)
        for (index, url) in files.enumerated() {
            progress?(index, files.count, url)
            results.append(await importOne(url, placement: placement, seen: &seen))
        }
        return results
    }

    private func expandDirectories(_ urls: [URL]) -> [URL] {
        urls.flatMap { url -> [URL] in
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                return [url]  
            }
            guard isDirectory.boolValue else { return [url] }
            let children = (try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            )) ?? []
            return expandDirectories(children.sorted {
                // As the Finder lists them: "100_" after "99_", not after "09_".
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            })
        }
    }

    private func importOne(_ url: URL, placement: LibraryHome.Placement, seen: inout Set<String>?) async -> Result {
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            return Result(fileURL: url, outcome: .skipped(reason: "unreadable file"))
        }
        let type = UTType(filenameExtension: url.pathExtension) ?? .data
        do {
            if type.conforms(to: .image) {
                return Result(fileURL: url, outcome: try await importImage(url, placement: placement, seen: &seen))
            }
            if type.conforms(to: .audio) {
                return Result(fileURL: url, outcome: try await importAudio(url, placement: placement))
            }
            if type.conforms(to: .movie) || type.conforms(to: .video) {
                return Result(fileURL: url, outcome: try await importVideo(url, placement: placement, seen: &seen))
            }
            return Result(fileURL: url, outcome: .skipped(reason: "not a media file (\(type.identifier))"))
        } catch {
            return Result(fileURL: url, outcome: .skipped(reason: String(describing: error)))
        }
    }

    private func importImage(_ url: URL, placement: LibraryHome.Placement, seen: inout Set<String>?) async throws -> Result.Outcome {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else {
            return .skipped(reason: "unreadable image")
        }
        let hash = try await storeBlob(url)
        if Self.alreadyHas(hash, seen: &seen) { return .duplicate }
        let folder = placement.folder(for: .media)
        var item = MediaItem(
            id: UUID().uuidString,
            name: url.deletingPathExtension().lastPathComponent,
            mediaKind: .image,
            classification: MediaLibraryCategory.defaultClassification(forFolder: folder),
            fileHash: hash,
            fileName: url.lastPathComponent,
            fileStatus: .ready,
            statusDetail: "",
            tags: [], favorite: false, collections: [], loops: false,
            inPoint: nil, outPoint: nil, durationSeconds: nil,
            pixelWidth: Self.uprightSize(properties).width,
            pixelHeight: Self.uprightSize(properties).height
        )
        item.folder = placement.folder(for: .media)
        _ = try await client.create(item, area: placement.area(for: .media)).value
        return .media(id: item.id, status: .ready)
    }

    private func importAudio(_ url: URL, placement: LibraryHome.Placement) async throws -> Result.Outcome {
        let asset = AVURLAsset(url: url)
        let duration = try? await asset.load(.duration).seconds
        let hash = try await storeBlob(url)
        var item = AudioItem(
            id: UUID().uuidString,
            name: url.deletingPathExtension().lastPathComponent,
            fileHash: hash,
            fileName: url.lastPathComponent,
            tags: [], favorite: false,
            durationSeconds: duration
        )
        item.folder = placement.folder(for: .audio)
        _ = try await client.create(item, area: placement.area(for: .audio)).value
        return .audio(id: item.id)
    }

    private func importVideo(_ url: URL, placement: LibraryHome.Placement, seen: inout Set<String>?) async throws -> Result.Outcome {
        let asset = AVURLAsset(url: url)
        let probe = await Self.probeVideo(asset)
        let hash = try await storeBlob(url)
        if Self.alreadyHas(hash, seen: &seen) { return .duplicate }
        let folder = placement.folder(for: .media)
        var item = MediaItem(
            id: UUID().uuidString,
            name: url.deletingPathExtension().lastPathComponent,
            mediaKind: .video,
            classification: MediaLibraryCategory.defaultClassification(forFolder: folder),
            fileHash: hash,
            fileName: url.lastPathComponent,
            fileStatus: probe.status,
            statusDetail: probe.detail,
            tags: [], favorite: false, collections: [], loops: false,
            inPoint: nil, outPoint: nil,
            durationSeconds: probe.duration,
            pixelWidth: probe.width,
            pixelHeight: probe.height
        )
        item.folder = placement.folder(for: .media)
        _ = try await client.create(item, area: placement.area(for: .media)).value
        return .media(id: item.id, status: probe.status)
    }

    /// True when the import is skipping what it has and has this file;
    /// otherwise notes it, so a second copy later in the same import is
    /// caught too.
    private static func alreadyHas(_ hash: String, seen: inout Set<String>?) -> Bool {
        guard seen != nil else { return false }
        return seen?.insert(hash).inserted == false
    }

    private func storeBlob(_ url: URL) async throws -> String {
        let blobs = self.blobs
        return try await Task.detached(priority: .userInitiated) {
            try blobs.store(fileURL: url)
        }.value
    }

    struct VideoProbe {
        var status: MediaFileStatus
        var detail: String
        var duration: Double?
        var width: Int?
        var height: Int?
    }

    static func probeVideo(_ asset: AVURLAsset) async -> VideoProbe {
        do {
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                return VideoProbe(status: .needsTranscode, detail: "no video track", duration: nil, width: nil, height: nil)
            }
            let (stored, descriptions, transform) = try await track.load(
                .naturalSize, .formatDescriptions, .preferredTransform)
            // A portrait phone video is stored landscape with a turn; its
            // size is the size it shows at.
            let turned = CGRect(origin: .zero, size: stored).applying(transform)
            let size = CGSize(width: abs(turned.width), height: abs(turned.height))
            let duration = try await asset.load(.duration).seconds
            let codecs = descriptions.map(CMFormatDescriptionGetMediaSubType)
            let unplayable = codecs.filter { !playableCodecs.contains($0) }
            let status: MediaFileStatus = unplayable.isEmpty ? .ready : .needsTranscode
            let detail = unplayable.isEmpty
                ? ""
                : "unsupported codec: \(unplayable.map(Self.fourCC).joined(separator: ", "))"
            return VideoProbe(
                status: status, detail: detail, duration: duration,
                width: Int(size.width), height: Int(size.height)
            )
        } catch {
            return VideoProbe(
                status: .needsTranscode,
                detail: "unreadable by AVFoundation: \(error.localizedDescription)",
                duration: nil, width: nil, height: nil
            )
        }
    }

    /// A file already in the blob store read for MediaDetails: a picture's
    /// size, or a video's length, size and whether it plays here.
    public static func probe(fileURL: URL, kind: MediaKind) async -> MediaDetails.Probe {
        switch kind {
        case .image:
            guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            else { return MediaDetails.Probe(status: .ready, detail: "unreadable image", duration: nil, width: nil, height: nil) }
            return MediaDetails.Probe(
                status: .ready, detail: "", duration: nil,
                width: uprightSize(properties).width,
                height: uprightSize(properties).height)
        case .video:
            let video = await probeVideo(AVURLAsset(url: fileURL))
            return MediaDetails.Probe(
                status: video.status, detail: video.detail, duration: video.duration,
                width: video.width, height: video.height)
        }
    }

    /// A picture's size the right way up: EXIF orientations 5 to 8 (a
    /// portrait phone photo) turn it a quarter, so width and height swap.
    nonisolated static func uprightSize(_ properties: [CFString: Any]) -> (width: Int?, height: Int?) {
        let width = properties[kCGImagePropertyPixelWidth] as? Int
        let height = properties[kCGImagePropertyPixelHeight] as? Int
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return (5...8).contains(orientation) ? (height, width) : (width, height)
    }

    static func fourCC(_ code: CMVideoCodecType) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }
        return String(bytes: bytes, encoding: .ascii) ?? String(code)
    }
}
