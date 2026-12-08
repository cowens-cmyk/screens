import AppKit
import Observation
import PresenterCore
import QuartzCore
import RenderEngine
import SwiftUI

/// The window backdrop's colors: a heavily blurred copy of what's on the
/// main LED screen (AmbientColors.field), a few colors across and down that
/// ShellBackdrop runs together into one soft gradient.
///
/// Kept off the show's back: the screen is drawn tiny (64 wide) off screen
/// only after something changes on air, once the show is still and any
/// transition is over (RemoteFrames), and at most every few seconds; a field
/// close to the one up is left as it is, so a ticking clock or a looping
/// video never redraws the window. Videos draw from their poster.
@MainActor
@Observable
final class AmbientPalette {
    static let shared = AmbientPalette()
    static let enabledKey = "appearance.backdropFollowsAudience"

    /// The field's colors, `AmbientColors.fieldColumns` across, top row
    /// first. The last field stays here when the screen goes black, so the
    /// backdrop fades out from it rather than from grey.
    private(set) var colors: [Color] = Array(
        repeating: Color(red: 0.02, green: 0.022, blue: 0.03),
        count: AmbientColors.fieldColumns * AmbientColors.fieldRows)
    /// Whether the field is up; off, the backdrop's own glows show.
    private(set) var showsField = false
    /// Changes with every new field, for the crossfade.
    private(set) var version = 0

    /// The fewest seconds between two looks at the screen.
    static let spacing: Duration = .seconds(2)

    @ObservationIgnored private var lastScene: RenderScene?
    @ObservationIgnored private var lastPicture: String?
    @ObservationIgnored private var lastField: [AmbientRGB]?
    @ObservationIgnored private var lastLook: ContinuousClock.Instant?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private let frames = RemoteFrames(width: 64)

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// Called after every change on air: the room's scene, and the media id
    /// of the picture or video filling it (for a video's poster). The same
    /// again does nothing.
    func follow(scene: RenderScene, pictureID: String?, model: AppModel, render: RenderContext) {
        guard Self.isEnabled else {
            pending?.cancel()
            lastScene = nil
            lastPicture = nil
            set(nil)
            return
        }
        guard scene != lastScene || pictureID != lastPicture else { return }
        lastScene = scene
        lastPicture = pictureID
        pending?.cancel()
        let wait = lastLook.map { max(.zero, Self.spacing - $0.duration(to: .now)) } ?? .zero
        pending = Task { @MainActor [weak self, weak model] in
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard !Task.isCancelled, let self, let model else { return }
            self.lastLook = .now
            let poster = await Self.poster(pictureID, model: model)
            // Drawn a few seconds ahead, as the remote does, so a slide's
            // build-in isn't caught half drawn.
            let shot = await self.frames.picture(scene: scene, at: CACurrentMediaTime() + 10, render: render)
            guard !Task.isCancelled else { return }
            let field = await Task.detached(priority: .utility) { Self.field(shot: shot, poster: poster) }.value
            guard !Task.isCancelled else { return }
            self.set(field)
        }
    }

    private static func poster(_ mediaID: String?, model: AppModel) async -> CGImage? {
        guard let mediaID, let item = model.media(mediaID) else { return nil }
        if let ready = ThumbnailStore.shared.posterNow(for: item, id: mediaID, blobs: model.blobs) { return ready }
        guard let blobs = model.blobs else { return nil }
        return await ThumbnailStore.shared.poster(for: item, blobs: blobs, priority: .utility)
    }

    private func set(_ field: [AmbientRGB]?) {
        guard !AmbientColors.nearlySame(field, lastField) else { return }
        lastField = field
        if let field {
            colors = field.map { Color(red: $0.r, green: $0.g, blue: $0.b) }
        }
        showsField = field != nil
        version += 1
    }

    /// The poster filling the frame, the drawn screen over it (videos with no
    /// still are see-through there), read back at 32×18.
    nonisolated static func field(shot: CGImage?, poster: CGImage?) -> [AmbientRGB]? {
        guard shot != nil || poster != nil else { return nil }
        let width = 32, height = 18
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                      data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                      bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            let frame = CGRect(x: 0, y: 0, width: width, height: height)
            context.interpolationQuality = .medium
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(frame)
            if let poster { context.draw(poster, in: filling(poster, frame)) }
            if let shot { context.draw(shot, in: frame) }
            return true
        }
        guard drawn else { return nil }
        // CGContext rows run bottom up; AmbientColors reads top down.
        var pixels: [AmbientRGB] = []
        pixels.reserveCapacity(width * height)
        for y in (0 ..< height).reversed() {
            for x in 0 ..< width {
                let i = (y * width + x) * 4
                pixels.append(AmbientRGB(r: Double(bytes[i]) / 255, g: Double(bytes[i + 1]) / 255, b: Double(bytes[i + 2]) / 255))
            }
        }
        return AmbientColors.field(pixels: pixels, width: width, height: height)
    }

    /// The picture scaled to cover `frame`, centered, as a background fills
    /// the screen.
    private nonisolated static func filling(_ image: CGImage, _ frame: CGRect) -> CGRect {
        guard image.width > 0, image.height > 0 else { return frame }
        let scale = max(frame.width / CGFloat(image.width), frame.height / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        return CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height)
    }
}
