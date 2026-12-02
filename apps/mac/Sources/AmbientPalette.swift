import AppKit
import Observation
import PresenterCore
import SwiftUI

/// The window backdrop's two glow colors, taken from what's on the main LED
/// screen (AmbientColors): from the poster of the picture or video live
/// there, worked out as the live content changes (never per frame, never by
/// reading the outputs), off the main thread. Nil colors are the defaults.
@MainActor
@Observable
final class AmbientPalette {
    static let shared = AmbientPalette()
    static let enabledKey = "appearance.backdropFollowsAudience"

    private(set) var topRight: Color?
    private(set) var lowerLeft: Color?
    /// Changes with every new pair, for the crossfade.
    private(set) var version = 0

    @ObservationIgnored private var following: String?
    @ObservationIgnored private var retries = 0

    /// Called as the screens change: the media id of the picture filling
    /// the main screen, or nil for none. The same one again does nothing.
    func follow(_ mediaID: String?, model: AppModel) {
        guard UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true else {
            if topRight != nil { set(nil) }
            return
        }
        guard mediaID != following else { return }
        following = mediaID
        retries = 0
        load(mediaID, model: model)
    }

    private func load(_ mediaID: String?, model: AppModel) {
        guard let mediaID, let item = model.media(mediaID) else { return set(nil) }
        guard let poster = ThumbnailStore.shared.posterNow(for: item, id: mediaID, blobs: model.blobs) else {
            // Not drawn yet: asked for, looked at again shortly.
            guard retries < 4 else { return }
            retries += 1
            Task { @MainActor [weak self, weak model] in
                try? await Task.sleep(for: .seconds(1))
                guard let self, let model, self.following == mediaID else { return }
                self.load(mediaID, model: model)
            }
            return
        }
        Task.detached(priority: .utility) {
            let picked = Self.colors(of: poster)
            await MainActor.run { [weak self] in
                guard let self, self.following == mediaID else { return }
                self.set(picked)
            }
        }
    }

    private func set(_ picked: (topRight: AmbientRGB, lowerLeft: AmbientRGB)?) {
        topRight = picked.map { Color(red: $0.topRight.r, green: $0.topRight.g, blue: $0.topRight.b) }
        lowerLeft = picked.map { Color(red: $0.lowerLeft.r, green: $0.lowerLeft.g, blue: $0.lowerLeft.b) }
        version += 1
    }

    /// The poster drawn into 32×18 and read back.
    nonisolated static func colors(of image: CGImage) -> (topRight: AmbientRGB, lowerLeft: AmbientRGB)? {
        let width = 32, height = 18
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // CGContext rows run bottom up; AmbientColors reads top down.
        var pixels: [AmbientRGB] = []
        pixels.reserveCapacity(width * height)
        for y in (0 ..< height).reversed() {
            for x in 0 ..< width {
                let i = (y * width + x) * 4
                pixels.append(AmbientRGB(r: Double(bytes[i]) / 255, g: Double(bytes[i + 1]) / 255, b: Double(bytes[i + 2]) / 255))
            }
        }
        return AmbientColors.pick(pixels: pixels, width: width, height: height)
    }
}
