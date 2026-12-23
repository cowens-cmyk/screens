import AppKit
import PresenterCore
import SwiftUI

/// The media bin's selection: which tiles are in it, and the tiles shown, in
/// order. Its own object, read only by the tiles and the bar under them, so
/// a click re-runs those and not the bin.
@MainActor @Observable final class MediaBinSelector {
    private(set) var selection = MediaBinSelection()
    @ObservationIgnored private(set) var order: [String] = []

    /// The tiles about to be asked about, while where they're used is looked
    /// up. A big library takes a moment, and the trash button shows it.
    var asking: Set<String> = []

    func show(_ order: [String]) {
        self.order = order
        var kept = selection
        kept.keep(only: order)
        if kept != selection { selection = kept }
    }

    /// The keys held as the click was made, not a moment later when the app
    /// gets to it.
    static var keys: NSEvent.ModifierFlags {
        guard let event = NSApp.currentEvent, [.leftMouseDown, .leftMouseUp].contains(event.type) else {
            return NSEvent.modifierFlags
        }
        return event.modifierFlags
    }

    /// A click on a tile, by the keys held: Command adds or takes away one,
    /// Shift selects up to it.
    func click(_ id: String) {
        let keys = Self.keys
        selection.click(id, keys.contains(.shift) ? .extend : keys.contains(.command) ? .toggle : .plain, order: order)
    }

    /// The check on a tile's corner: no key needed.
    func check(_ id: String) {
        selection.click(id, Self.keys.contains(.shift) ? .extend : .toggle, order: order)
    }

    func selectAll() { selection.selectAll(order) }

    func clear() {
        if selection != MediaBinSelection() { selection.clear() }
    }

    func isSelected(_ id: String) -> Bool { selection.contains(id) }

    /// What an action on this tile reaches: the whole selection when the
    /// tile is part of it, otherwise only the tile.
    func targets(of id: String) -> [String] { selection.targets(of: id, order: order) }

    /// What a drag of this tile carries; nil when more are selected than go
    /// anywhere at once.
    func dragPayload(of id: String) -> String? {
        if isSelected(id), selection.count > MediaDrag.most { return nil }
        return MediaDrag.payload(for: targets(of: id)) ?? id
    }

    var selected: [String] { selection.ordered(order) }
}

/// The trash and check buttons on a tile, over it and outside its click,
/// double-click and drag: a press that slips a little is still a press, not
/// the start of a drag. Each reaches well past the circle that's drawn.
struct MediaBinTileButtons: View {
    let hover: MediaBinHover
    let selector: MediaBinSelector
    let id: String
    let name: String
    let delete: () -> Void

    var body: some View {
        let hovered = hover.hoveredID == id
        let selected = selector.isSelected(id)
        let many = selector.selection.count > 1
        HStack(alignment: .top, spacing: 0) {
            if hovered || (selected && many) {
                Button { selector.check(id) } label: {
                    Image(systemName: selected ? "checkmark" : "circle")
                        .font(.system(size: selected ? 12 : 14, weight: .bold))
                        .foregroundStyle(selected ? .white : .white.opacity(0.9))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(selected ? Color.accentColor : .black.opacity(0.6)))
                        .overlay(Circle().strokeBorder(.white.opacity(selected ? 0.9 : 0), lineWidth: 1.5))
                        .padding(6)
                        .frame(width: 42, height: 44, alignment: .topLeading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help(selected ? "Take it out of the selection" : "Select it, along with any others")
                .accessibilityLabel(selected ? "Deselect \(name)" : "Select \(name)")
            }
            Spacer(minLength: 0)
            if hovered {
                let count = selected && many ? selector.selection.count : 1
                Button(action: delete) {
                    MediaBinTrashFace(busy: selector.asking.contains(id))
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help(count > 1 ? "Delete these \(count)…" : "Delete \u{201C}\(name)\u{201D}…")
                .accessibilityLabel(count > 1 ? "Delete \(count) items" : "Delete \(name)")
            }
        }
    }
}

/// A 32-point trash circle in a 50-point corner, all of it pressable. Red
/// under the pointer, so it's plain the press will land, and turning from the
/// press until the question opens.
private struct MediaBinTrashFace: View {
    let busy: Bool
    @State private var over = false

    var body: some View {
        Image(systemName: "trash.fill")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .opacity(busy ? 0 : 1)
            .overlay { if busy { ProgressView().controlSize(.small).tint(.white) } }
            .frame(width: 32, height: 32)
            .background(Circle().fill(over || busy ? Color.red : Color.black.opacity(0.7)))
            .padding(5)
            .frame(width: 50, height: 46, alignment: .topTrailing)
            .contentShape(Rectangle())
            .onHover { over = $0 }
    }
}

/// What follows the pointer while tiles are dragged: the picture, and how
/// many there are when it's more than one.
struct MediaBinDragPreview: View {
    let model: AppModel
    let selector: MediaBinSelector
    let id: String

    var body: some View {
        let count = selector.targets(of: id).count
        ZStack(alignment: .topTrailing) {
            ZStack {
                if count > 1 {
                    card(Color(white: 0.35)).offset(x: 8, y: 8)
                    card(Color(white: 0.5)).offset(x: 4, y: 4)
                }
                card(.black).overlay {
                    if model.media(id) != nil {
                        PosterImage(model: model, mediaId: id)
                            .frame(width: 144, height: 81)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else {
                        Image(systemName: "music.note").foregroundStyle(.white)
                    }
                }
            }
            if count > 1 {
                Text("\(count)")
                    .font(.system(size: 13, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .frame(minWidth: 24, minHeight: 24)
                    .background(Capsule().fill(Color.red))
                    .offset(x: 8, y: -8)
            }
        }
        .padding(12)
    }

    private func card(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(color)
            .strokeBorder(.white.opacity(0.4), lineWidth: 1)
            .frame(width: 144, height: 81)
    }
}

/// Under the grid while more than one tile is selected: how many, and what
/// can be done with all of them.
struct MediaBinSelectionBar<Move: View>: View {
    let selector: MediaBinSelector
    let canAdd: Bool
    let add: ([String]) -> Void
    let delete: ([String]) -> Void
    @ViewBuilder let move: ([String]) -> Move

    var body: some View {
        let ids = selector.selected
        if ids.count > 1 {
            VStack(spacing: 0) {
                Divider()
                HStack(spacing: 8) {
                    Text("\(ids.count) selected")
                        .font(.callout.weight(.semibold).monospacedDigit())
                        .lineLimit(1)
                        .fixedSize()
                    Button("Clear") { selector.clear() }
                        .buttonStyle(.link)
                        .help("Select nothing")
                    if ids.count > MediaDrag.most {
                        Text("Add or drag up to \(MediaDrag.most) at a time")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Button("Add to Plan") { add(ids) }
                        .disabled(!canAdd || ids.count > MediaDrag.most)
                    Menu("Move to") { move(ids) }
                        .fixedSize()
                    Button(role: .destructive) { delete(ids) } label: {
                        Label("Delete…", systemImage: "trash")
                    }
                    .disabled(!selector.asking.isEmpty)
                    .tint(.red)
                }
                .controlSize(.large)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .background(Color.accentColor.opacity(0.12))
        }
    }
}

/// A right-click menu worked out when it opens, not with every tile.
struct MediaBinMenu<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}

/// The scrolling grid, with its empty space clickable down to the bottom:
/// a click there selects nothing.
struct MediaBinScroll<Content: View>: View {
    let clear: () -> Void
    let content: Content
    @State private var height: CGFloat = 0

    init(clear: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.clear = clear
        self.content = content()
    }

    var body: some View {
        ScrollView {
            content
                .frame(maxWidth: .infinity, minHeight: height, alignment: .top)
                .background { Color.clear.contentShape(Rectangle()).onTapGesture(perform: clear) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
    }
}

/// Delete and ⌘A for the media bin. The slides beside it answer both keys
/// too, so the bin takes them only after a click inside it, until a click
/// anywhere else in the window or a key that moves through the slides. While
/// it has them, Delete with nothing selected does nothing, rather than
/// reaching a slide.
struct MediaBinKeys: NSViewRepresentable {
    let enabled: Bool
    let selectAll: () -> Void
    let delete: () -> Void

    /// The bin that has the keys now.
    private(set) static weak var owner: NSView?

    /// Whether a key is the bin's, for the slides' own handler to stand
    /// aside (SlideClipboardKeyMonitor).
    static func takes(_ event: NSEvent) -> Bool {
        guard let owner, let window = owner.window, window === event.window else { return false }
        return isDelete(event) || isSelectAll(event)
    }

    /// Delete or ⌘A with nothing else held.
    static func isDelete(_ event: NSEvent) -> Bool {
        (event.keyCode == 51 || event.keyCode == 117)
            && event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
    }

    static func isSelectAll(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command
            && event.charactersIgnoringModifiers?.lowercased() == "a"
    }

    @MainActor final class Coordinator {
        var monitor: Any?
        weak var view: NSView?
        var enabled = false
        /// The press going on now began in the bin.
        private var pressed = false
        var selectAll: () -> Void = {}
        var delete: () -> Void = {}

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .leftMouseDragged, .leftMouseUp, .keyDown]
            ) { [weak self] event in
                nonisolated(unsafe) let event = event
                return MainActor.assumeIsolated { self?.takes(event) ?? false } ? nil : event
            }
        }

        func remove() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if let view, MediaBinKeys.owner === view { MediaBinKeys.owner = nil }
        }

        /// Whether a press is on the bin itself: inside it, and not on a
        /// panel or button floating over it. SwiftUI's own views answer the
        /// hit test, so it looks for the bin's scroll view around the hit.
        /// (`visibleRect` won't do: a view that doesn't clip reports more
        /// than its own bounds, so every press in the window was the bin's.)
        private static func isOver(_ view: NSView, _ event: NSEvent, in window: NSWindow) -> Bool {
            guard view.bounds.contains(view.convert(event.locationInWindow, from: nil)),
                  let content = window.contentView else { return false }
            let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
            let bin = view.convert(view.bounds, to: nil).insetBy(dx: 1, dy: 1)
            var hit = content.hitTest(point)
            while let over = hit {
                if over is NSScrollView, over.convert(over.bounds, to: nil).contains(bin) { return true }
                hit = over.superview
            }
            return false
        }

        private func takes(_ event: NSEvent) -> Bool {
            guard let view, let window = view.window, event.window === window else { return false }
            switch event.type {
            case .leftMouseDown, .rightMouseDown:
                pressed = enabled && Self.isOver(view, event, in: window)
                if pressed {
                    MediaBinKeys.owner = view
                } else if MediaBinKeys.owner === view {
                    MediaBinKeys.owner = nil
                }
                return false
            case .leftMouseDragged:
                // A tile on its way out: where it lands has the keys next,
                // so Delete there can't ask to delete the bin's files. AppKit
                // keeps a drag's mouse-up to itself, so the one below means
                // it was only a click with a shaky hand.
                if pressed, MediaBinKeys.owner === view { MediaBinKeys.owner = nil }
                return false
            case .leftMouseUp:
                if pressed, enabled { MediaBinKeys.owner = view }
                pressed = false
                return false
            default:
                break
            }
            guard enabled, MediaBinKeys.owner === view else { return false }
            guard window.attachedSheet == nil, NSApp.modalWindow == nil,
                  !(window.firstResponder is NSText), !TopBarSearch.blocks(window) else { return false }
            if MediaBinKeys.isDelete(event) {
                if !event.isARepeat { delete() }
                return true
            }
            if MediaBinKeys.isSelectAll(event) {
                selectAll()
                return true
            }
            if event.modifierFlags.isDisjoint(with: [.command, .control]) { MediaBinKeys.owner = nil }
            return false
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.view = view
        sync(context.coordinator)
        context.coordinator.install()
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { sync(context.coordinator) }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) { coordinator.remove() }

    private func sync(_ coordinator: Coordinator) {
        coordinator.enabled = enabled
        coordinator.selectAll = selectAll
        coordinator.delete = delete
    }
}
