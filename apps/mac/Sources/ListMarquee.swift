import AppKit
import SwiftUI

extension View {

    func listMarquee(
        active: Bool, rowFrames: [CGRect],
        began: @escaping (NSEvent.ModifierFlags) -> Void,
        changed: @escaping (CGRect) -> Void,
        ended: @escaping () -> Void,
        pressedRow: @escaping (CGPoint, NSEvent.ModifierFlags) -> (() -> Void)? = { _, _ in nil },
        pressedControl: @escaping (CGPoint) -> (() -> Void)? = { _ in nil },
        listening: @escaping () -> Bool = { true }
    ) -> some View {
        listMarquee(
            active: active, rowFrames: { rowFrames }, began: began, changed: changed,
            ended: ended, pressedRow: pressedRow, pressedControl: pressedControl, listening: listening)
    }

    /// The row frames are asked for at each press, so a list can keep them
    /// out of its own state (see `RowFrameStore`).
    func listMarquee(
        active: Bool, rowFrames: @escaping () -> [CGRect],
        began: @escaping (NSEvent.ModifierFlags) -> Void,
        changed: @escaping (CGRect) -> Void,
        ended: @escaping () -> Void,
        pressedRow: @escaping (CGPoint, NSEvent.ModifierFlags) -> (() -> Void)? = { _, _ in nil },
        pressedControl: @escaping (CGPoint) -> (() -> Void)? = { _ in nil },
        listening: @escaping () -> Bool = { true }
    ) -> some View {
        background {
            GeometryReader { proxy in
                ListMarqueeMonitor(
                    active: active, origin: proxy.frame(in: .global).origin,
                    rowFrames: rowFrames,
                    began: began, changed: changed, ended: ended, pressedRow: pressedRow,
                    pressedControl: pressedControl, listening: listening)
            }
        }
    }

    func reportingGlobalFrame(id: String, into frames: Binding<[String: CGRect]>) -> some View {
        background {
            GeometryReader { proxy in
                let frame = proxy.frame(in: .global)
                Color.clear
                    .onAppear { if frames.wrappedValue[id] != frame { frames.wrappedValue[id] = frame } }
                    .onChange(of: frame) { _, frame in
                        if frames.wrappedValue[id] != frame { frames.wrappedValue[id] = frame }
                    }
                    .onDisappear { frames.wrappedValue.removeValue(forKey: id) }
            }
        }
    }

    func reportingGlobalFrame(id: String, into store: RowFrameStore) -> some View {
        background {
            GeometryReader { proxy in
                let frame = proxy.frame(in: .global)
                Color.clear
                    .onAppear { store.set(id, frame) }
                    .onChange(of: frame) { _, frame in store.set(id, frame) }
                    .onDisappear { store.set(id, nil) }
            }
        }
    }
}

/// Each row's frame in a list, kept out of the list's own state. Every row
/// writes its frame as the list scrolls, folds or gains a row; as `@State`
/// each of those writes re-ran the whole list. Only the frame of the row
/// being followed (the current item, for its highlight) is observed.
@MainActor @Observable final class RowFrameStore {
    @ObservationIgnored private(set) var frames: [String: CGRect] = [:]
    @ObservationIgnored var followedID: String? {
        didSet { follow() }
    }
    private(set) var followedFrame: CGRect?

    func set(_ id: String, _ frame: CGRect?) {
        guard frames[id] != frame else { return }
        frames[id] = frame
        if id == followedID { follow() }
    }

    private func follow() {
        let frame = followedID.flatMap { frames[$0] }
        if followedFrame != frame { followedFrame = frame }
    }
}

struct ListMarqueeBand: View {
    let rect: CGRect?

    var body: some View {
        if let rect {
            GeometryReader { proxy in
                let origin = proxy.frame(in: .global).origin
                Rectangle()
                    .fill(Color.accentColor.opacity(0.12))
                    .overlay {
                        Rectangle()
                            .strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 1)
                    }
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX - origin.x, y: rect.minY - origin.y)
            }
            .allowsHitTesting(false)
        }
    }
}

private struct ListMarqueeMonitor: NSViewRepresentable {
    let active: Bool

    let origin: CGPoint
    let rowFrames: () -> [CGRect]
    let began: (NSEvent.ModifierFlags) -> Void
    let changed: (CGRect) -> Void
    let ended: () -> Void

    let pressedRow: (CGPoint, NSEvent.ModifierFlags) -> (() -> Void)?
    /// A control in a row that must not select it (a plan row's Actions
    /// bolt): its press is taken here, before the list sees it, and its
    /// action runs instead.
    let pressedControl: (CGPoint) -> (() -> Void)?
    /// Asked at each press: false while the list is in a folded panel,
    /// built but hidden, where the press belongs to whatever is under it.
    let listening: () -> Bool

    static let clickSlop: CGFloat = 4

    final class FlippedView: NSView {
        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    final class Coordinator {
        var monitor: Any?
        var active = false
        var origin = CGPoint.zero
        var rowFrames: () -> [CGRect] = { [] }
        var began: (NSEvent.ModifierFlags) -> Void = { _ in }
        var changed: (CGRect) -> Void = { _ in }
        var ended: () -> Void = {}
        var pressedRow: (CGPoint, NSEvent.ModifierFlags) -> (() -> Void)? = { _, _ in nil }
        var pressedControl: (CGPoint) -> (() -> Void)? = { _ in nil }
        var listening: () -> Bool = { true }
        weak var view: FlippedView?

        private var start: CGPoint?

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
            ) { [weak self] event in
                self?.handle(event)
            }
        }

        func remove() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            start = nil
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            switch event.type {
            case .leftMouseDown:

                guard listening(), let view, let window = view.window, event.window === window,
                      !ResizeGripView.covers(event.locationInWindow, in: window)
                else { return event }
                let local = view.convert(event.locationInWindow, from: nil)
                let point = local.applying(.init(translationX: origin.x, y: origin.y))
                guard view.bounds.contains(local) else { return event }
                if let control = pressedControl(point) {
                    // Swallowed: no selection, drag or reselect for the row.
                    runIfClick(control, pressedAt: NSEvent.mouseLocation)
                    return nil
                }
                if rowFrames().contains(where: { $0.contains(point) }) {
                    if let click = pressedRow(point, event.modifierFlags) {
                        runIfClick(click, pressedAt: NSEvent.mouseLocation)
                    }
                    return event
                } else if active {
                    start = point
                    focusList(under: event, in: window)
                    began(event.modifierFlags)
                    return nil
                } else {
                    return event
                }
            case .leftMouseDragged:
                guard let start, let view else { return event }
                let raw = view.convert(event.locationInWindow, from: nil)

                let point = CGPoint(
                    x: min(max(raw.x, 0), view.bounds.width) + origin.x,
                    y: min(max(raw.y, 0), view.bounds.height) + origin.y)
                changed(CGRect(
                    x: min(start.x, point.x), y: min(start.y, point.y),
                    width: abs(point.x - start.x), height: abs(point.y - start.y)))
                return nil
            case .leftMouseUp:
                guard start != nil else { return event }
                start = nil
                ended()
                return nil
            default:
                return event
            }
        }

        private func runIfClick(_ click: @escaping () -> Void, pressedAt: NSPoint) {
            nonisolated(unsafe) let click = click
            RunLoop.main.perform(inModes: [.default]) {
                MainActor.assumeIsolated {
                    let now = NSEvent.mouseLocation
                    if hypot(now.x - pressedAt.x, now.y - pressedAt.y) <= ListMarqueeMonitor.clickSlop {
                        click()
                    }
                }
            }
        }

        private func focusList(under event: NSEvent, in window: NSWindow) {
            var target = window.contentView?.hitTest(event.locationInWindow)
            while let candidate = target, !candidate.acceptsFirstResponder {
                target = candidate.superview
            }
            if let target, window.firstResponder !== target {
                window.makeFirstResponder(target)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func sizeThatFits(
        _ proposal: ProposedViewSize, nsView: FlippedView, context: Context
    ) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func makeNSView(context: Context) -> FlippedView {
        let view = FlippedView()
        context.coordinator.view = view
        sync(context.coordinator)
        return view
    }

    func updateNSView(_ nsView: FlippedView, context: Context) {
        context.coordinator.view = nsView
        sync(context.coordinator)
    }

    static func dismantleNSView(_ nsView: FlippedView, coordinator: Coordinator) {
        coordinator.remove()
    }

    private func sync(_ coordinator: Coordinator) {
        coordinator.active = active
        coordinator.origin = origin
        coordinator.rowFrames = rowFrames
        coordinator.began = began
        coordinator.changed = changed
        coordinator.ended = ended
        coordinator.pressedRow = pressedRow
        coordinator.pressedControl = pressedControl
        coordinator.listening = listening

        coordinator.install()
    }
}
