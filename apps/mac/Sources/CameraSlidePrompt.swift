import AppKit
import CameraKit
import PresenterCore

/// Asks for a network camera's name and address, to add it.
@MainActor
enum NetworkCameraPrompt {
    static func ask(name: String? = nil) -> (name: String, address: CameraAddress)? {
        let alert = NSAlert()
        alert.messageText = "Network Camera"
        alert.informativeText = "A camera that sends its picture over the network, like a PTZOptics camera. Type the address it has on your network."
        let nameField = NSTextField(string: name ?? nextName())
        let addressField = NSTextField(string: "")
        addressField.placeholderString = "10.1.2.40"
        alert.accessoryView = CameraSlidePrompt.form([("Name:", nameField), ("Address:", addressField)])
        alert.addButton(withTitle: name == nil ? "Add" : "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = addressField
        while alert.runModal() == .alertFirstButtonReturn {
            let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let address = CameraAddress(addressField.stringValue) else {
                alert.informativeText = "\u{201C}\(addressField.stringValue)\u{201D} isn't a camera address. It's four numbers with dots between them, like 10.1.2.40."
                continue
            }
            return (name.isEmpty ? nextName() : name, address)
        }
        return nil
    }

    private static func nextName() -> String {
        let taken = Set(VideoInputInventory.shared.entries.map { $0.name.lowercased() })
        return (1...).lazy.map { "Camera \($0)" }.first { !taken.contains($0.lowercased()) } ?? "Camera"
    }
}

/// Asks which camera a slide shows, and the preset it goes to first.
@MainActor
enum CameraSlidePrompt {
    /// The camera slide's menu item: for a new slide, or one that has a
    /// camera already.
    static func choose() -> NewSlideChoice? {
        ask(current: nil).map { .camera($0.shot, name: $0.name) }
    }

    /// Whether a slide shows one of this Mac's cameras, so its menu offers
    /// to change it.
    static func isCameraSlide(_ slide: Slide) -> Bool {
        guard let shot = CameraSlides.shots(on: slide).first else { return false }
        return cameras.contains { $0.id == shot.inputID }
    }

    /// Another camera or preset for a slide; nil when cancelled.
    static func change(_ slide: Slide) -> ((Slide) -> Slide)? {
        guard let current = CameraSlides.shots(on: slide).first, let picked = ask(current: current) else { return nil }
        let old = VideoInputInventory.shared.entry(id: current.inputID)?.name
        return { CameraSlides.setting(picked.shot, camera: picked.name, oldCamera: old, on: $0) }
    }

    /// Everything with a lens or a feed; web pages aren't cameras. The
    /// network ones first, since those can move.
    private static var cameras: [VideoInputInventory.Entry] {
        let entries = VideoInputInventory.shared.entries.filter { $0.isAssigned && $0.kind != .web }
        return entries.filter { $0.kind == .network } + entries.filter { $0.kind != .network }
    }

    private static func ask(current: CameraSlides.Shot?) -> (shot: CameraSlides.Shot, name: String)? {
        if cameras.isEmpty {
            guard let camera = NetworkCameraPrompt.ask() else { return nil }
            VideoInputInventory.shared.createNetworkCamera(name: camera.name, address: camera.address)
        }
        let cameras = cameras
        let alert = NSAlert()
        alert.messageText = current == nil ? "Camera Slide" : "Camera"
        alert.informativeText = "The camera's live picture fills the slide. With a preset, the camera moves there first, and the slide goes up once it has arrived."
        let popup = NSPopUpButton()
        for camera in cameras {
            popup.menu?.addItem(withTitle: camera.name, action: nil, keyEquivalent: "")
        }
        if let current, let index = cameras.firstIndex(where: { $0.id == current.inputID }) {
            popup.selectItem(at: index)
        }
        let preset = NSTextField(string: current?.preset.map(String.init) ?? "")
        preset.placeholderString = "none: show it where it is"
        alert.accessoryView = form([("Camera:", popup), ("Go to preset:", preset)])
        alert.addButton(withTitle: current == nil ? "Add" : "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = preset
        while alert.runModal() == .alertFirstButtonReturn {
            let camera = cameras[max(popup.indexOfSelectedItem, 0)]
            let typed = preset.stringValue.trimmingCharacters(in: .whitespaces)
            if typed.isEmpty { return (CameraSlides.Shot(inputID: camera.id), camera.name) }
            guard camera.kind == .network else {
                alert.informativeText = "\(camera.name) isn't a network camera, so Screens can't move it. Leave the preset empty."
                continue
            }
            guard let number = Int(typed), CameraPreset.range.contains(number) else {
                alert.informativeText = "\u{201C}\(typed)\u{201D} isn't a preset. Type its number, like 5, or leave it empty."
                continue
            }
            return (CameraSlides.Shot(inputID: camera.id, preset: number), camera.name)
        }
        return nil
    }

    static func form(_ rows: [(String, NSView)]) -> NSView {
        let grid = NSGridView(views: rows.map { [NSTextField(labelWithString: $0.0), $0.1] })
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 8
        for (_, field) in rows {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 210).isActive = true
        }
        grid.frame = NSRect(origin: .zero, size: grid.fittingSize)
        return grid
    }
}
