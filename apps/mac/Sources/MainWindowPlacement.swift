import AppKit

/// Screens' main window lives on the left display. This Mac's two monitors
/// are the same model, and after a restart macOS can bring the window back
/// on the other one, so at launch and whenever displays change the main
/// window moves to the leftmost display, filling it. On by default;
/// Settings › General turns it off.
@MainActor
enum MainWindowPlacement {
    static let enabledKey = "window.mainOnLeftDisplay"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    private static var observer: NSObjectProtocol?

    static func watch() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { _ in
            // Displays settle over a moment after they change.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                place()
            }
        }
        // The launch placement waits for the plan view (PlanShell calls
        // placeOnceReady): while the library opens the window is sized to
        // the small loading view.
    }

    private static var placedAtLaunch = false

    /// Called when the plan view first shows.
    static func placeOnceReady() {
        guard !placedAtLaunch else { return }
        placedAtLaunch = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            place()
        }
    }

    private static var mainWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true && $0.isVisible }
    }

    /// The leftmost display, by the arrangement in System Settings › Displays.
    static func leftScreen(_ screens: [NSScreen]) -> NSScreen? {
        screens.min { $0.frame.minX < $1.frame.minX }
    }

    /// The window's frame on the left display: filling it when it filled
    /// the display it came from, otherwise its own size, at the top left.
    nonisolated static func frame(for window: CGRect, from old: CGRect?, to new: CGRect) -> CGRect {
        if let old, abs(window.width - old.width) < 40, abs(window.height - old.height) < 40 { return new }
        let size = CGSize(width: min(window.width, new.width), height: min(window.height, new.height))
        return CGRect(x: new.minX, y: new.maxY - size.height, width: size.width, height: size.height)
    }

    static func place() {
        guard isEnabled, NSScreen.screens.count > 1,
              let window = mainWindow, !window.styleMask.contains(.fullScreen),
              let left = leftScreen(NSScreen.screens)
        else { return }
        if window.screen == left { return }
        window.setFrame(frame(for: window.frame, from: window.screen?.visibleFrame, to: left.visibleFrame),
                        display: true, animate: false)
        DiagnosticsStore.shared.note("window.placed", detail: "main window moved to the left display (\(left.localizedName))")
    }
}
