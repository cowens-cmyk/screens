import Foundation

/// A slide that shows a web browser (a game, a site): Screens opens its
/// address in a Chrome window of its own (app mode: no tabs or address bar)
/// or mirrors a browser window already open, and puts that window, live, on
/// every screen while the slide is up. The operator clicks in the window.
public enum BrowserSlides {
    /// The browsers a slide can mirror, by bundle id.
    public static let browsers: [(bundleID: String, name: String)] = [
        ("com.google.Chrome", "Chrome"), ("com.apple.Safari", "Safari"), ("com.microsoft.edgemac", "Edge"),
        ("company.thebrowser.Browser", "Arc"), ("org.mozilla.firefox", "Firefox"), ("com.brave.Browser", "Brave"),
    ]

    /// Sidekick Pro (youth games): its audience display, opened as a window
    /// (Window › New Audience Display (Windowed)), is what goes on the
    /// screens; its main window stays on the Mac as the control screen.
    public static let sidekickBundleID = "com.downloadyouthministry.SidekickMobile"
    public static let sidekickDisplayTitle = "Sidekick - Display"

    /// Every app a slide can show a window of: the browsers and Sidekick Pro.
    public static let apps: [(bundleID: String, name: String)] = browsers + [(sidekickBundleID, "Sidekick Pro")]

    public static func appName(_ bundleID: String?) -> String {
        apps.first { $0.bundleID == bundleID }?.name ?? "browser"
    }

    /// A slide that shows Sidekick Pro's audience display, live.
    public static func newSidekickSlide(id: String = UUID().uuidString) -> Slide {
        Slide(id: id, name: "Sidekick Pro", objects: [], unthemed: true,
              browser: BrowserSource(mirrorBundleId: sidekickBundleID, mirrorTitle: sidekickDisplayTitle))
    }

    public static func isSidekick(_ source: BrowserSource?) -> Bool {
        source?.mirrorBundleId == sidekickBundleID
    }

    /// Which of an app's windows to show (an index into `windows`): the one
    /// titled as chosen, else the one on screen, else the first. Sidekick
    /// shows only its audience display, never the control window or the
    /// stage display, so with no display open there's nothing to show.
    public static func pickWindow(bundleID: String, title wanted: String?,
                                  windows: [(title: String, onScreen: Bool)]) -> Int? {
        let titles = windows.map { $0.title.lowercased() }
        if bundleID == sidekickBundleID {
            let exact = sidekickDisplayTitle.lowercased()
            return titles.firstIndex(of: exact)
                ?? titles.firstIndex { $0.hasPrefix("sidekick -") && $0.contains("display") && !$0.contains("stage") }
        }
        let wanted = (wanted ?? "").lowercased()
        return titles.firstIndex { !wanted.isEmpty && $0.contains(wanted) }
            ?? windows.firstIndex { $0.onScreen } ?? (windows.isEmpty ? nil : 0)
    }

    // MARK: Zoom

    /// The zoom steps, as a browser's own: a page opened from its address
    /// is zoomed as a page (it lays out again, bigger or smaller); a window
    /// shown as it is (Sidekick, a browser already open) can only be
    /// enlarged, its middle filling the screens.
    public static let zoomSteps: [Double] = [0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3]

    public static func zoom(_ source: BrowserSource?) -> Double {
        guard let zoom = source?.zoom, zoom.isFinite, zoom > 0 else { return 1 }
        return min(max(zoom, lowestZoom(source)), zoomSteps.last ?? 3)
    }

    /// A page zooms out too; a window's picture only in.
    public static func lowestZoom(_ source: BrowserSource?) -> Double {
        normalized(source?.url) != nil ? (zoomSteps.first ?? 0.5) : 1
    }

    /// The next step in (+1) or out (−1), or 100% (0); nil at the end.
    public static func steppedZoom(_ source: BrowserSource?, by step: Int) -> Double? {
        let current = zoom(source)
        let next: Double?
        switch step {
        case 0: next = 1
        case 1...: next = zoomSteps.first { $0 > current + 0.001 }
        default: next = zoomSteps.last { $0 < current - 0.001 && $0 >= lowestZoom(source) }
        }
        guard let next, abs(next - current) > 0.001 else { return nil }
        return next
    }

    /// Two settings that differ only in zoom: zooming the live slide
    /// changes it in place rather than opening its window again.
    public static func sameExceptZoom(_ a: BrowserSource, _ b: BrowserSource) -> Bool {
        var a = a, b = b
        a.zoom = nil
        b.zoom = nil
        return a == b
    }

    /// The part of a shown window that fills the screens: below the crop
    /// at the top, and its middle 1/zoom when enlarged.
    public static func pictureRect(content: CGRect, cropTop: Double, zoom: Double) -> CGRect {
        let crop = max(0, min(cropTop, content.height - 100))
        let width = content.width, height = content.height - crop
        let zoom = max(zoom, 1)
        let w = width / zoom, h = height / zoom
        return CGRect(x: (width - w) / 2, y: crop + (height - h) / 2, width: w, height: h)
    }

    /// The page script for a zoom: the page drawn at that size, kept
    /// through the page's own reloads.
    public static func zoomScript(_ zoom: Double) -> String {
        let value = abs(zoom - 1) < 0.001 ? "" : String(format: "%.2f", zoom)
        return """
        (() => { const z = "\(value)"; const a = () => { if (document.documentElement) document.documentElement.style.zoom = z; }; \
        a(); document.addEventListener("DOMContentLoaded", a); })()
        """
    }

    /// How much to crop off the top of a mirrored browser window to hide its
    /// tabs and address bar.
    public static let browserBarHeight: Double = 80

    /// The address as typed, made into one a browser opens: "kahoot.it"
    /// gets https://. Nil for nothing typed.
    public static func normalized(_ raw: String?) -> String? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        if text.contains("://") { return text }
        return "https://" + text
    }

    /// Whether a slide's browser has something to show yet.
    public static func isReady(_ source: BrowserSource?) -> Bool {
        guard let source else { return false }
        return normalized(source.url) != nil || !(source.mirrorBundleId ?? "").isEmpty
    }

    /// A new, blank browser slide: no theme (so nothing covers the page),
    /// waiting for its address.
    public static func newSlide(id: String = UUID().uuidString, url: String? = nil) -> Slide {
        Slide(id: id, name: "Browser", objects: [], unthemed: true, browser: BrowserSource(url: url))
    }

    /// The Hope Students Game deck with its Browser slide, after the Hope
    /// Students background (a copy of `firstSlide`) when the deck has no
    /// slide of its own yet. A deck that got its Browser slide before the
    /// background was found gets the background in front. Nil when there's
    /// nothing to add.
    public static func addingBrowserSlide(to deck: Presentation, firstSlide: Slide?) -> Presentation? {
        var deck = deck
        var changed = false
        if !deck.slides.contains(where: { $0.browser == nil }), var first = firstSlide {
            first.id = UUID().uuidString
            deck.slides.insert(first, at: 0)
            changed = true
        }
        if !deck.slides.contains(where: { $0.browser != nil }) {
            deck.slides.append(newSlide())
            changed = true
        }
        return changed ? deck : nil
    }
}
