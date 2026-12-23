import PresenterCore
import SlideScene
import SwiftUI

/// A song's order, made by dragging: every section of the song across the
/// top, the order it's sung in below. Drag a section down into place (or
/// click it to add it at the end), drag a block along the order to move
/// it, click its × to take it out. Every change can be undone
/// with ⌘Z.
///
/// It edits the order the plan item plays. An item on "Default" (the
/// order the slides are in), and a song with no arrangement, get a new one
/// with the first change, and the plan item is set to it.
struct SongOrderEditor: View {
    let model: AppModel
    let presentationID: String
    /// The plan item whose order this is, when opened from a plan.
    var planItem: (serviceID: String, itemID: String)?
    var arrangementID: String?

    @State private var dropBefore: Int?
    @State private var hovered: Int?
    @State private var createdID: String?

    private var presentation: Presentation? { model.presentation(presentationID) }
    private var sections: [PresentationSection] { presentation?.sections ?? [] }

    /// The arrangement being edited, if the song has one yet.
    private var arrangement: Arrangement? {
        guard let presentation else { return nil }
        let arrangements = presentation.arrangements ?? []
        if planItem != nil, createdID == nil, arrangementID?.isEmpty != false,
           SongOrderEdit.editableBaseOrder(of: presentation) != nil { return nil }
        for id in [createdID, arrangementID, presentation.defaultArrangementId].compactMap({ $0 }) {
            if let found = arrangements.first(where: { $0.id == id }) { return found }
        }
        return arrangements.first
    }

    private var order: [String] {
        if let arrangement { return arrangement.sectionIds }
        return presentation.map(SongOrderEdit.baseOrder) ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Sections").font(.headline)
                Text("Drag a section into the order below, or click it to add it at the end.")
                    .font(.caption).foregroundStyle(.secondary)
                WrapLayout(spacing: PillSize.gap, lineSpacing: PillSize.gap) {
                    ForEach(sections) { section in
                        chip(section.name, section: section)
                            .onTapGesture { change { SongOrderEdit.inserting(section.id, before: nil, in: $0) } }
                            .draggable(SongOrderEdit.sectionPayload(section.id))
                            .help("\(slideCount(section.id)) slide\(slideCount(section.id) == 1 ? "" : "s")")
                    }
                    if sections.isEmpty {
                        Text("This song has no sections yet.").font(.caption).foregroundStyle(.tertiary)
                    }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Order").font(.headline)
                    if let name = arrangement?.name {
                        Text(name).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Duplicate Arrangement", systemImage: "plus.square.on.square", action: duplicate)
                        .controlSize(.small)
                        .disabled(order.isEmpty)
                        .help("Edit a copy of this arrangement; the original stays as it is")
                }
                Text("Drag to move. Click × to take a section out; right-click for more. ⌘Z undoes.")
                    .font(.caption).foregroundStyle(.secondary)
                WrapLayout(spacing: PillSize.gap, lineSpacing: PillSize.gap) {
                    ForEach(Array(order.enumerated()), id: \.offset) { index, sectionID in
                        orderChip(index: index, sectionID: sectionID)
                    }
                    if order.isEmpty {
                        Text("Drag sections here")
                            .font(.caption).foregroundStyle(.tertiary)
                            .padding(.vertical, 6)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
                .padding(8)
                .background(Color.primary.opacity(dropBefore == order.count ? 0.08 : 0.04),
                            in: RoundedRectangle(cornerRadius: 8))
                // Dropped on the empty part of the order: at the end.
                .dropDestination(for: String.self) { payloads, _ in
                    defer { dropBefore = nil }
                    return payloads.first.map { drop($0, before: nil) } ?? false
                } isTargeted: { over in
                    dropBefore = over ? order.count : (dropBefore == order.count ? nil : dropBefore)
                }
            }
        }
    }

    /// A block of the order. Its × is always there, inside the chip: one
    /// shown only on hover, sticking out of the chip, vanished as the
    /// pointer moved onto it. Right-click has the same and more.
    private func orderChip(index: Int, sectionID: String) -> some View {
        let section = sections.first { $0.id == sectionID }
        return chip(section?.name ?? "Deleted Section", section: section, trailingRoom: PillSize.remove - 13)
            .overlay(alignment: .trailing) {
                Button {
                    change { SongOrderEdit.removing(at: index, in: $0) }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, hovered == index ? Color.red : Color.secondary)
                        .frame(width: PillSize.remove, height: PillSize.height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Take this out of the order (⌘Z undoes)")
            }
            .overlay(alignment: .leading) {
                if dropBefore == index {
                    Capsule().fill(Color.accentColor).frame(width: PillSize.bar, height: PillSize.height)
                        .offset(x: -(PillSize.gap + PillSize.bar) / 2)
                }
            }
            .onHover { inside in
                if inside { hovered = index } else if hovered == index { hovered = nil }
            }
            .contextMenu {
                Button("Remove") { change { SongOrderEdit.removing(at: index, in: $0) } }
                Button("Sing Again Right After") { change { SongOrderEdit.duplicating(at: index, in: $0) } }
                Divider()
                Button("Move Earlier") { change { SongOrderEdit.moving(from: index, before: index - 1, in: $0) } }
                    .disabled(index == 0)
                Button("Move Later") { change { SongOrderEdit.moving(from: index, before: index + 2, in: $0) } }
                    .disabled(index >= order.count - 1)
            }
            .draggable(SongOrderEdit.blockPayload(index))
            .dropDestination(for: String.self) { payloads, _ in
                defer { dropBefore = nil }
                return payloads.first.map { drop($0, before: index) } ?? false
            } isTargeted: { over in
                if over { dropBefore = index } else if dropBefore == index { dropBefore = nil }
            }
    }

    private func chip(_ name: String, section: PresentationSection?, trailingRoom: CGFloat = 0) -> some View {
        let fill = section?.resolvedColorHex(paletteColors: model.groupColors).flatMap(GroupColor.color)
        return Text(name)
            .font(.system(size: 14, weight: .medium))
            .lineLimit(1)
            .padding(.leading, 13)
            .padding(.trailing, 13 + trailingRoom)
            .frame(height: PillSize.height)
            .background((fill ?? .secondary).opacity(0.25), in: Capsule())
            .overlay(Capsule().strokeBorder((fill ?? .secondary).opacity(0.6), lineWidth: 1))
            .contentShape(Capsule())
    }

    private func slideCount(_ sectionID: String) -> Int {
        presentation?.slides.count { $0.sectionId == sectionID } ?? 0
    }

    private func drop(_ text: String, before index: Int?) -> Bool {
        switch SongOrderEdit.payload(text) {
        case .section(let id):
            guard sections.contains(where: { $0.id == id }) else { return false }
            change { SongOrderEdit.inserting(id, before: index, in: $0) }
            return true
        case .block(let from):
            change { SongOrderEdit.moving(from: from, before: index, in: $0) }
            return true
        case nil:
            return false
        }
    }

    /// A copy of the arrangement, which this editor (and the plan item, when
    /// opened from a plan) then uses, so the original stays as it was.
    private func duplicate() {
        model.duplicateArrangement(presentationID, arrangementID: arrangement?.id) { copy in
            createdID = copy.id
            if let planItem {
                model.setServiceItemArrangement(planItem.serviceID, itemID: planItem.itemID, arrangementID: copy.id)
            }
        }
    }

    /// Applies an edit to the order and registers its undo (⌘Z).
    private func change(_ edit: ([String]) -> [String]) {
        let before = order
        let after = edit(before)
        guard after != before else { return }
        guard arrangement != nil else { return start(after) }
        write(after)
        model.moveUndo.registerMove(
            label: "Song Order",
            undo: { write(before); return true },
            redo: { write(after); return true })
    }

    private func write(_ ids: [String]) {
        guard let arrangement else { return }
        model.updateArrangement(presentationID, arrangementID: arrangement.id) { $0.sectionIds = ids }
    }

    /// The first change to the plain slide order: the song's new
    /// arrangement, and the plan item's.
    private func start(_ ids: [String]) {
        guard let presentation else { return }
        model.startSongOrder(ids, for: presentation, label: "Song Order") { id in
            createdID = id
            if let planItem {
                model.setServiceItemArrangement(planItem.serviceID, itemID: planItem.itemID, arrangementID: id)
            }
        }
    }
}

/// The editor in a sheet, for the plan's Edit Song Order….
struct SongOrderSheet: View {
    let model: AppModel
    let presentationID: String
    var planItem: (serviceID: String, itemID: String)?
    var arrangementID: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Song Order — \(model.presentation(presentationID)?.name ?? "")").font(.title3.weight(.semibold))
            SongOrderEditor(model: model, presentationID: presentationID, planItem: planItem, arrangementID: arrangementID)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 720)
    }
}
