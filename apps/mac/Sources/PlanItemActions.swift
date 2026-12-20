import PresenterCore
import SwiftUI

/// A plan item's own action list, edited from the Actions panel.
struct PlanItemActionList {
    let name: String
    let actions: Binding<[SlideAction]>
}

/// The bolt at the end of every plan row: how many things the item does as
/// it goes up (its own macros and Prism cue, and its presentation's slide
/// actions, stage layouts, livestream looks and camera presets). Hover
/// lists them; a click opens the Actions panel for it.
///
/// A press on the bolt never reaches the list: the run order's click
/// monitor takes it first (see `RunOrderList.boltPressed`), so the row is
/// not selected, dragged or jumped back to, and nothing goes live.
struct PlanItemActionsBolt: View {
    let model: AppModel
    let item: ServiceItem
    var timers: [(id: String, name: String)] = []
    /// Off in run-only mode: the bolt only shows what's there.
    let editable: Bool
    /// Drawn as a chip, like Key and Slide Show in the plan page's item
    /// headers, rather than a plain glyph in a plan row.
    var chip = false

    var body: some View {
        let presentation = item.itemKind == .presentation ? model.presentation(item.refId) : nil
        let count = PlanItemActions.count(item: item, presentation: presentation)
        HStack(spacing: 1) {
            Image(systemName: count == 0 ? "bolt" : "bolt.fill")
            Text("\(count)").monospacedDigit()
        }
        .font(chip ? .caption : .caption2)
        .foregroundStyle(count == 0 ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary))
        .padding(.horizontal, chip ? 6 : 2)
        .padding(.vertical, chip ? 2 : 0)
        .background { if chip { Capsule().fill(.quaternary) } }
        .frame(minHeight: chip ? 0 : 18)
        .contentShape(Rectangle())
        .fixedSize()
        .help(PlanItemActions.summary(
            item: item, presentation: presentation, model: model, timers: timers, editable: editable))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Actions: \(count)")
        .accessibilityAddTraits(editable ? .isButton : [])
    }
}

/// The plan item whose Actions panel is open.
struct PlanItemActionsTarget: Identifiable { let id: String }

@MainActor
enum PlanItemActions {
    /// Only items that can carry actions: headers have their own lighting
    /// menu and nothing else.
    static func carriesActions(_ item: ServiceItem) -> Bool {
        item.itemKind != .header
    }

    static func count(item: ServiceItem, presentation: Presentation?) -> Int {
        (item.actions?.count ?? 0) + (presentation.map(PresentationActions.count(in:)) ?? 0)
    }

    /// Up to this many per group in the hover list.
    private static let perGroup = 6

    /// The hover text: what goes with the item, grouped as the panel's
    /// filter groups it.
    static func summary(
        item: ServiceItem, presentation: Presentation?, model: AppModel,
        timers: [(id: String, name: String)], editable: Bool
    ) -> String {
        let label = { (action: SlideAction) in slideActionLabel(action, model: model, timers: timers) }
        var lines: [String] = []
        let count = count(item: item, presentation: presentation)
        lines.append(count == 0 ? "No actions" : "\(count) action\(count == 1 ? "" : "s")")

        if let own = item.actions, !own.isEmpty {
            lines.append("When this item goes live: " + own.map(label).joined(separator: ", "))
        }
        if let presentation, let type = PresentationTypes.category(of: presentation) {
            let typeActions = PresentationTypeActions.actions(for: type, model: model)
            if !typeActions.isEmpty {
                lines.append("Every \(type) presentation: " + typeActions.map(label).joined(separator: ", "))
            }
        }
        if let presentation {
            for group in PresentationActions.grouped(in: presentation) {
                let shown = group.entries.prefix(perGroup).map { slide, entry in
                    "slide \(slide + 1) \(describe(entry, model: model, label: label))"
                }
                let more = group.entries.count - shown.count
                lines.append(group.category.title + ": " + shown.joined(separator: "; ")
                    + (more > 0 ? "; +\(more) more" : ""))
            }
        } else if item.itemKind == .presentation {
            lines.append("Slides still loading")
        }
        if editable { lines.append("Click to see and edit them.") }
        return lines.joined(separator: "\n")
    }

    private static func describe(
        _ entry: PresentationActions.Entry, model: AppModel, label: (SlideAction) -> String
    ) -> String {
        switch entry {
        case .action(let action): label(action)
        case .stageLayout(let id): "Stage: " + ActionWording.stageLayout(id, model: model)
        case .livestream(let design): "Livestream: " + ActionWording.stream(design, model: model)
        case .camera(let shot): ActionWording.camera(shot)
        }
    }
}

/// What a bolt opens: the Actions panel for the item's presentation, with
/// the item's own actions on top, or for anything else (a video, a song not
/// yet in the library) just the item's own actions. The presentation is
/// checked out as the editor does but with nothing drawn (no render
/// context), so editing here never touches an output.
struct PlanItemActionsSheet: View {
    let model: AppModel
    let serviceID: String
    let itemID: String

    @Environment(\.dismiss) private var dismiss
    @State private var editor: SlideEditorModel?
    @State private var failed = false

    private var item: ServiceItem? {
        (try? model.service(serviceID))?.items.first { $0.id == itemID }
    }

    var body: some View {
        Group {
            if let item {
                let own = PlanItemActionList(name: displayName(item), actions: actionsBinding)
                if item.itemKind == .presentation, !item.refId.isEmpty, !failed {
                    if let editor {
                        PresentationActionsSheet(model: editor, planItem: own) { slideID in
                            model.openInEditor(entryID: item.refId, slideID: slideID)
                            HotDefaults.setAppMode(.edit)
                        }
                    } else {
                        ProgressView().frame(width: 640, height: 400)
                    }
                } else {
                    SlideActionsSheet(model: model, slideName: own.name, actions: own.actions)
                }
            } else {
                ContentUnavailableView("Item not found", systemImage: "bolt.slash")
                    .frame(width: 400, height: 240)
                    .overlay(alignment: .bottomTrailing) {
                        Button("Done") { dismiss() }.padding()
                    }
            }
        }
        .task(id: itemID) {
            guard let item, item.itemKind == .presentation, !item.refId.isEmpty, editor == nil else { return }
            let built = await SlideEditorModel(appModel: model, render: nil, presentationID: item.refId)
            if Task.isCancelled {
                built?.endSession()
            } else if let built {
                editor = built
            } else {
                failed = true
            }
        }
        .onDisappear { editor?.endSession() }
    }

    private func displayName(_ item: ServiceItem) -> String {
        model.entry(item.refId)?.name ?? item.name
    }

    private var actionsBinding: Binding<[SlideAction]> {
        Binding(
            get: { item?.actions ?? [] },
            set: { actions in
                model.updateService(serviceID) { service in
                    guard let index = service.items.firstIndex(where: { $0.id == itemID }) else { return }
                    service.items[index].actions = actions.isEmpty ? nil : actions
                }
            }
        )
    }
}
