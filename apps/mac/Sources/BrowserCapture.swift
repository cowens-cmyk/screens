import AppKit
import AVFoundation
import CoreMedia
import Observation
import PresenterCore
import RenderEngine
import ScreenCaptureKit

/// A Browser slide's window, live: a Chrome window opened for its address
/// (app mode, 1920×1080, the normal Chrome profile so logins stay) or a
/// browser window already open, recorded with ScreenCaptureKit like the Web
/// Page input and handed to the media engine as a live source. Its sound is
/// measured into the Levels meter. Chrome is needed only when a slide asks
/// for it; Screens runs without it.
@MainActor
@Observable
final class BrowserCapture {
    enum State: Equatable {
        case starting, capturing, needsPermission
        case failed(String)
    }

    let slideID: String
    let source: BrowserSource
    let engineID: String
    private(set) var state: State = .starting
    @ObservationIgnored let frames = Locked<CVPixelBuffer?>(nil)
    @ObservationIgnored var onAudio: (@Sendable (AVAudioPCMBuffer) -> Void)?
    @ObservationIgnored private var stream: SCStream?
    @ObservationIgnored private var output: BrowserStreamOutput?
    @ObservationIgnored private var stopped = false

    static let chromeBundleID = "com.google.Chrome"
    static let size = CGSize(width: 1920, height: 1080)

    init(slideID: String, source: BrowserSource) {
        self.slideID = slideID
        self.source = source
        engineID = "input::browser::" + slideID
    }

    func start() async {
        guard CGPreflightScreenCaptureAccess() else {
            state = .needsPermission
            note("Screen Recording permission needed (System Settings › Privacy & Security)")
            CGRequestScreenCaptureAccess()
            return
        }
        let window: SCWindow?
        if let url = BrowserSlides.normalized(source.url) {
            window = await openInChrome(url)
        } else {
            window = await findOpenWindow()
        }
        guard !stopped else { return }
        guard let window else { return }
        await capture(window)
    }

    func stop() {
        stopped = true
        if let stream { Task { try? await stream.stopCapture() } }
        stream = nil
        output = nil
        frames.value = nil
    }

    /// Application Support/Screens/Browser Profile.
    static var profileDirectory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("Screens/Browser Profile", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: Finding the window

    private func browserWindows(_ bundleID: String) async -> [SCWindow] {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        else { return [] }
        return content.windows.filter {
            $0.owningApplication?.bundleIdentifier == bundleID && $0.frame.width >= 300 && $0.frame.height >= 200
        }
    }

    /// Opens the address in its own Chrome app window and finds that window:
    /// the Chrome window that wasn't there before.
    private func openInChrome(_ url: String) async -> SCWindow? {
        guard let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.chromeBundleID) else {
            fail("Google Chrome isn't installed on this Mac")
            return nil
        }
        let before = Set(await browserWindows(Self.chromeBundleID).map(\.windowID))
        // Screens' own Chrome profile: a Chrome of its own (so the size is
        // honored and only its sound reaches the mixer), with its own
        // sign-ins for game sites, kept between nights. A Chrome already
        // running only brings itself forward, so this always starts a new
        // copy; when Screens' Chrome is already up, that copy hands the
        // window to it and quits.
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = false
        configuration.arguments = [
            "--user-data-dir=\(Self.profileDirectory.path)",
            "--no-first-run", "--no-default-browser-check",
            "--autoplay-policy=no-user-gesture-required",
            "--window-size=\(Int(Self.size.width)),\(Int(Self.size.height))", "--window-position=0,0",
            "--app=\(url)",
        ]
        do {
            _ = try await NSWorkspace.shared.openApplication(at: chrome, configuration: configuration)
        } catch {
            fail("Chrome didn't open: \(error.localizedDescription)")
            return nil
        }
        // The window shows up a moment later.
        for _ in 0 ..< 40 {
            if stopped { return nil }
            if let new = await browserWindows(Self.chromeBundleID).first(where: { !before.contains($0.windowID) }) {
                note("opened \(url) in Chrome")
                return new
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        fail("the Chrome window for \(url) didn't appear")
        return nil
    }

    /// A browser window already open: the chosen browser's, titled as chosen
    /// (or its frontmost one).
    private func findOpenWindow() async -> SCWindow? {
        guard let bundleID = source.mirrorBundleId, !bundleID.isEmpty else {
            fail("no web address or window chosen")
            return nil
        }
        let windows = await browserWindows(bundleID)
        let title = source.mirrorTitle?.lowercased() ?? ""
        let match = windows.first { !title.isEmpty && ($0.title ?? "").lowercased().contains(title) }
            ?? windows.first { $0.isOnScreen } ?? windows.first
        if match == nil { fail("no open \(BrowserSlides.browsers.first { $0.bundleID == bundleID }?.name ?? "browser") window") }
        return match
    }

    // MARK: Recording it

    private func capture(_ window: SCWindow) async {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        configuration.width = Int(Self.size.width)
        configuration.height = Int(Self.size.height)
        let crop = source.cropTop ?? 0
        if crop > 0 {
            let rect = filter.contentRect
            configuration.sourceRect = CGRect(x: 0, y: crop, width: rect.width, height: max(rect.height - crop, 100))
        }
        configuration.scalesToFit = true
        configuration.preservesAspectRatio = true
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.queueDepth = 6
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2

        let output = BrowserStreamOutput(frames: frames, onAudio: onAudio) { [weak self] message in
            Task { @MainActor in self?.fail(message) }
        }
        let stream = SCStream(filter: filter, configuration: configuration, delegate: output)
        do {
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
            try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: output.audioQueue)
            try await stream.startCapture()
        } catch {
            fail("capture failed: \(error.localizedDescription)")
            return
        }
        guard !stopped else {
            try? await stream.stopCapture()
            return
        }
        self.stream = stream
        self.output = output
        state = .capturing
        note("capturing \(window.owningApplication?.applicationName ?? "browser") window \"\(window.title ?? "")\"")
    }

    private func fail(_ message: String) {
        state = .failed(message)
        note(message)
    }

    private func note(_ message: String) {
        DiagnosticsStore.shared.note("browser.slide", detail: message)
    }
}

/// Frames (newest complete one kept) and sound, off the main thread.
private final class BrowserStreamOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "screens.browser.capture", qos: .userInteractive)
    let audioQueue = DispatchQueue(label: "screens.browser.audio", qos: .userInitiated)
    private let frames: Locked<CVPixelBuffer?>
    private let onAudio: (@Sendable (AVAudioPCMBuffer) -> Void)?
    private let onError: @Sendable (String) -> Void

    init(frames: Locked<CVPixelBuffer?>, onAudio: (@Sendable (AVAudioPCMBuffer) -> Void)?,
         onError: @escaping @Sendable (String) -> Void) {
        self.frames = frames
        self.onAudio = onAudio
        self.onError = onError
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }
        switch type {
        case .screen:
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
                      sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let rawStatus = attachments.first?[.status] as? Int,
                  SCFrameStatus(rawValue: rawStatus) == .complete,
                  let pixelBuffer = sampleBuffer.imageBuffer
            else { return }
            frames.value = pixelBuffer
        case .audio:
            guard let onAudio, let buffer = Self.pcm(sampleBuffer) else { return }
            onAudio(buffer)
        default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onError("capture interrupted: \(error.localizedDescription)")
    }

    static func pcm(_ sample: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let description = CMSampleBufferGetFormatDescription(sample),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)
        else { return nil }
        var streamDescription = asbd.pointee
        guard let format = AVAudioFormat(streamDescription: &streamDescription) else { return nil }
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList) == noErr
        else { return nil }
        return buffer
    }
}
