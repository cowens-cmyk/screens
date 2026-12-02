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
