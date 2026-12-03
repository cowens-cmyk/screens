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
    private(set) var source: BrowserSource
    let engineID: String
    private(set) var state: State = .starting
    @ObservationIgnored let frames = Locked<CVPixelBuffer?>(nil)
    @ObservationIgnored var onAudio: (@Sendable (AVAudioPCMBuffer) -> Void)?
    @ObservationIgnored private var stream: SCStream?
    @ObservationIgnored private var output: BrowserStreamOutput?
    @ObservationIgnored private var audioStream: SCStream?
    @ObservationIgnored private var audioOutput: BrowserStreamOutput?
    @ObservationIgnored private var stopped = false
    /// Screens' own Chrome, when this slide opened it: quit when the slide
    /// leaves the screens so its sound stops too (Clear All included).
    @ObservationIgnored private var ownChromePID: pid_t?
    /// The page zoom of a slide opened from its address (Screens' Chrome).
    @ObservationIgnored private var pageZoom: ChromePageZoom?
    /// The shown window's size and the recording's settings, for zooming
    /// a shown window's picture while it's up.
    @ObservationIgnored private var contentRect: CGRect?
    @ObservationIgnored private var streamConfiguration: SCStreamConfiguration?

    static let chromeBundleID = "com.google.Chrome"
    private static var ownChromePIDs = Set<pid_t>()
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
        if let audioStream { Task { try? await audioStream.stopCapture() } }
        stream = nil
        output = nil
        pageZoom?.close()
        pageZoom = nil
        audioStream = nil
        audioOutput = nil
        if let pid = ownChromePID {
            ownChromePID = nil
            NSRunningApplication(processIdentifier: pid)?.terminate()
            note("closed Screens' Chrome")
        }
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
        let runningBefore = Set(NSRunningApplication.runningApplications(withBundleIdentifier: Self.chromeBundleID)
            .map(\.processIdentifier))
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
            // Sound from Chrome itself rather than a helper, so recording
            // Chrome hears it.
            "--disable-features=AudioServiceOutOfProcess",
            // Zoom from Screens' control bar: on this Mac only, any free
            // port, for this profile's Chrome alone.
            "--remote-debugging-port=0",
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
                // Only a Chrome this launch started (or Screens started
                // before) is Screens' to quit; never someone's own Chrome.
                if let pid = new.owningApplication?.processID,
                   !runningBefore.contains(pid) || Self.ownChromePIDs.contains(pid) {
                    Self.ownChromePIDs.insert(pid)
                    if stopped {
                        NSRunningApplication(processIdentifier: pid)?.terminate()
                        return nil
                    }
                    ownChromePID = pid
                }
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
        if bundleID == BrowserSlides.sidekickBundleID { return await waitForSidekickDisplay() }
        let match = await pick(bundleID)
        if match == nil { fail("no open \(BrowserSlides.appName(bundleID)) window") }
        return match
    }

    private func pick(_ bundleID: String) async -> SCWindow? {
        let windows = await browserWindows(bundleID)
        let index = BrowserSlides.pickWindow(
            bundleID: bundleID, title: source.mirrorTitle,
            windows: windows.map { (title: $0.title ?? "", onScreen: $0.isOnScreen) })
        return index.map { windows[$0] }
    }

    /// Sidekick Pro's audience display: Sidekick is started when it isn't
    /// running, and the slide waits (as long as it's up) for the display
    /// window, so opening it in Sidekick after the slide goes up still works.
    private func waitForSidekickDisplay() async -> SCWindow? {
        let bundleID = BrowserSlides.sidekickBundleID
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty,
           let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            _ = try? await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
            note("started Sidekick Pro")
        }
        var told = false
        while !stopped {
            if let window = await pick(bundleID) { return window }
            if !told {
                told = true
                fail("open Sidekick's audience display: in Sidekick Pro, Window › New Audience Display (Windowed)")
            }
            try? await Task.sleep(for: .seconds(1))
        }
        return nil
    }

    // MARK: Recording it

    private func capture(_ window: SCWindow) async {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        configuration.width = Int(Self.size.width)
        configuration.height = Int(Self.size.height)
        contentRect = filter.contentRect
        if let rect = pictureRect() { configuration.sourceRect = rect }
        configuration.scalesToFit = true
        configuration.preservesAspectRatio = true
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.queueDepth = 6
        // Sound comes from its own recording below: a window recording
        // hears only the window's process, and browsers play sound from
        // helper processes.
        configuration.capturesAudio = false

        let output = BrowserStreamOutput(frames: frames, onAudio: nil) { [weak self] message in
            Task { @MainActor in self?.fail(message) }
        }
        let stream = SCStream(filter: filter, configuration: configuration, delegate: output)
        do {
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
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
        streamConfiguration = configuration
        state = .capturing
        note("capturing \(window.owningApplication?.applicationName ?? "browser") window \"\(window.title ?? "")\"")
        if let url = BrowserSlides.normalized(source.url) {
            pageZoom = ChromePageZoom(profile: Self.profileDirectory, url: url)
            let zoom = BrowserSlides.zoom(source)
            if abs(zoom - 1) > 0.001 { await applyPageZoom(zoom) }
        }
        if let app = window.owningApplication { await captureSound(of: app) }
    }

    // MARK: Zoom

    /// The part of the window that fills the screens: a shown window's
    /// crop and enlargement (a page opened from its address zooms as a
    /// page instead, so it's recorded whole).
    private func pictureRect() -> CGRect? {
        guard let rect = contentRect else { return nil }
        let pageMode = BrowserSlides.normalized(source.url) != nil
        let zoom = pageMode ? 1 : BrowserSlides.zoom(source)
        let crop = source.cropTop ?? 0
        guard crop > 0 || zoom > 1.001 else { return nil }
        return BrowserSlides.pictureRect(content: CGRect(origin: .zero, size: rect.size), cropTop: crop, zoom: zoom)
    }

    /// Zooms while the slide is up: the page, or the shown window's picture.
    func setZoom(_ zoom: Double) {
        let wanted: Double? = abs(zoom - 1) < 0.001 ? nil : zoom
        guard wanted != source.zoom else { return }
        source.zoom = wanted
        if BrowserSlides.normalized(source.url) != nil {
            Task { await applyPageZoom(BrowserSlides.zoom(source)) }
        } else if let stream, let configuration = streamConfiguration, let size = contentRect?.size {
            configuration.sourceRect = pictureRect() ?? CGRect(origin: .zero, size: size)
            Task {
                do { try await stream.updateConfiguration(configuration) } catch {
                    note("zoom didn't apply: \(error.localizedDescription)")
                }
            }
            note("picture zoom \(Int((BrowserSlides.zoom(source) * 100).rounded()))%")
        }
    }

    private func applyPageZoom(_ zoom: Double) async {
        guard let pageZoom, !stopped else { return }
        let applied = await pageZoom.apply(zoom)
        note(applied ? "page zoom \(Int((zoom * 100).rounded()))%" : "page zoom couldn't reach Chrome (reopen the slide)")
    }

    /// The browser's sound: everything the window's app and its helper
    /// processes play, recorded on its own (a tiny, once-a-second picture
    /// that nothing uses) and measured into the Levels meter.
    private func captureSound(of app: SCRunningApplication) async {
        guard onAudio != nil,
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false),
              let display = content.displays.first
        else { return }
        let pid = app.processID
        let apps = content.applications.filter { $0.processID == pid || Self.parentPID(of: $0.processID) == pid }
        let filter = SCContentFilter(display: display, including: apps, exceptingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        let output = BrowserStreamOutput(frames: Locked(nil), onAudio: onAudio) { [weak self] message in
            Task { @MainActor in self?.note("sound: \(message)") }
        }
        let stream = SCStream(filter: filter, configuration: configuration, delegate: output)
        do {
            try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: output.audioQueue)
            try await stream.startCapture()
        } catch {
            note("sound capture failed: \(error.localizedDescription)")
            return
        }
        guard !stopped else {
            try? await stream.stopCapture()
            return
        }
        audioStream = stream
        audioOutput = output
        note("recording sound from \(apps.count) process(es)")
        try? await Task.sleep(for: .seconds(5))
        if !stopped { note("sound buffers in 5 s: \(output.audioBuffers.value)") }
    }

    nonisolated static func parentPID(of pid: pid_t) -> pid_t {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return 0 }
        return pid_t(info.pbi_ppid)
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
    let audioBuffers = Locked(0)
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
            audioBuffers.withLock { $0 += 1 }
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
