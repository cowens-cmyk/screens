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
        // The main window shows up once the library has opened.
        Task { @MainActor in
            for _ in 0 ..< 60 {
                if mainWindow != nil { break }
                try? await Task.sleep(for: .milliseconds(500))
            }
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

    static func place() {
        guard isEnabled, NSScreen.screens.count > 1,
              let window = mainWindow, !window.styleMask.contains(.fullScreen),
              let left = leftScreen(NSScreen.screens)
        else { return }
        if window.screen == left { return }
        window.setFrame(left.visibleFrame, display: true, animate: false)
        DiagnosticsStore.shared.note("window.placed", detail: "main window moved to the left display (\(left.localizedName))")
    }
}
