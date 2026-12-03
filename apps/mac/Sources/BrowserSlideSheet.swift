import PresenterCore
import ScreenCaptureKit
import SwiftUI

/// Right-click › Browser… on a slide: the web address Screens opens in its
/// own Chrome window, a browser window already open to show instead, or
/// Sidekick Pro's audience display.
struct BrowserSlideSheet: View {
    let model: AppModel
    let presentationID: String
    let slideID: String

    @Environment(\.dismiss) private var dismiss
    @State private var mirror = false
    @State private var sidekick = false
    @State private var url = ""
    @State private var windows: [(bundleID: String, app: String, title: String)] = []
    @State private var chosen = ""
    @State private var hideBar = true
    @State private var zoom = 1.0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Browser").font(.headline)
            Picker("", selection: kind) {
                Text("Open a web address").tag(0)
                Text("Show a browser window that's open").tag(1)
                Text("Show Sidekick Pro (its audience display)").tag(2)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            if sidekick {
                Text("When this slide goes up, Screens shows Sidekick Pro's audience display on every screen; run the game from Sidekick's own window on this Mac. Screens starts Sidekick if it's closed. Open the display once in Sidekick: Window › New Audience Display (Windowed). It can sit behind other windows; don't minimize it.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if mirror {
                Picker("Window", selection: $chosen) {
                    ForEach(windows, id: \.title) { window in
                        Text("\(window.app) — \(window.title)").tag(window.bundleID + "|" + window.title)
                    }
                }
                Toggle("Hide the browser's tabs and address bar", isOn: $hideBar)
                if windows.isEmpty {
                    Text("No browser windows are open. Open the page in Chrome or Safari, then come back.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                TextField("kahoot.it, blooket.com/play, …", text: $url)
                    .textFieldStyle(.roundedBorder)
                Text("When this slide goes up, Screens opens the address in its own Chrome window (no tabs or address bar), sized for the screens, and shows it on every screen. Click in that window to run it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker("Zoom", selection: $zoom) {
                ForEach(BrowserSlides.zoomSteps.filter { $0 >= (mirror || sidekick ? 1 : 0) }, id: \.self) { step in
                    Text("\(Int((step * 100).rounded()))%").tag(step)
                }
            }
            .help("How big it shows on the screens; change it live from the bar under the slides")
            HStack {
                Button("Remove Browser", role: .destructive) { save(nil) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Save") { save(source) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 460)
        .task { await load() }
    }

    private var kind: Binding<Int> {
        Binding(get: { sidekick ? 2 : mirror ? 1 : 0 },
                set: { sidekick = $0 == 2; mirror = $0 == 1 })
    }

    private var source: BrowserSource {
        var made: BrowserSource
        if sidekick {
            made = BrowserSlides.newSidekickSlide().browser ?? BrowserSource()
        } else if mirror {
            let parts = chosen.split(separator: "|", maxSplits: 1).map(String.init)
            made = BrowserSource(
                mirrorBundleId: parts.first, mirrorTitle: parts.count > 1 ? parts[1] : nil,
                cropTop: hideBar ? BrowserSlides.browserBarHeight : nil)
        } else {
            made = BrowserSource(url: BrowserSlides.normalized(url))
        }
        made.zoom = abs(zoom - 1) < 0.001 ? nil : zoom
        made.zoom = made.zoom.map { _ in BrowserSlides.zoom(made) }
        if made.zoom == 1 { made.zoom = nil }
        return made
    }

    private func save(_ source: BrowserSource?) {
        _ = model.updateSlide(presentationID: presentationID, slideID: slideID, undoLabel: "Browser") { slide in
            slide.browser = source
            if source != nil { slide.unthemed = true }
        }
        dismiss()
    }

    private func load() async {
        let current = model.presentation(presentationID)?.slides.first { $0.id == slideID }?.browser
        url = current?.url ?? ""
        sidekick = BrowserSlides.isSidekick(current)
        mirror = current?.mirrorBundleId != nil && !sidekick
        hideBar = current.map { ($0.cropTop ?? 0) > 0 } ?? true
        let stored = BrowserSlides.zoom(current)
        zoom = BrowserSlides.zoomSteps.min { abs($0 - stored) < abs($1 - stored) } ?? 1
        let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let names = Dictionary(BrowserSlides.browsers.map { ($0.bundleID, $0.name) }, uniquingKeysWith: { a, _ in a })
        windows = (content?.windows ?? []).compactMap { window in
            guard let bundle = window.owningApplication?.bundleIdentifier, let name = names[bundle],
                  let title = window.title, !title.isEmpty, window.frame.width >= 300
            else { return nil }
            return (bundle, name, title)
        }
        if let current, let bundle = current.mirrorBundleId, !sidekick {
            chosen = bundle + "|" + (current.mirrorTitle ?? "")
        } else if let first = windows.first {
            chosen = first.bundleID + "|" + first.title
        }
    }
}

/// Right-click items for a slide: Browser… and Insert Browser Slide.
struct BrowserSlideMenu: View {
    let model: AppModel
    let presentationID: String
    let slide: Slide
    @Binding var editing: String?

    var body: some View {
        Button(slide.browser == nil ? "Browser…" : "Browser… ✓") { editing = slide.id }
        Button("Insert Browser Slide After") {
            let new = BrowserSlides.newSlide()
            model.updateSlides(presentationID: presentationID, undoLabel: "Insert Browser Slide") { presentation in
                let at = (presentation.slides.firstIndex { $0.id == slide.id } ?? presentation.slides.count - 1) + 1
                presentation.slides.insert(new, at: min(at, presentation.slides.count))
            }
            editing = new.id
        }
        Button("Insert Sidekick Pro Slide After") {
            let new = BrowserSlides.newSidekickSlide()
            model.updateSlides(presentationID: presentationID, undoLabel: "Insert Sidekick Pro Slide") { presentation in
                let at = (presentation.slides.firstIndex { $0.id == slide.id } ?? presentation.slides.count - 1) + 1
                presentation.slides.insert(new, at: min(at, presentation.slides.count))
            }
        }
    }
}
