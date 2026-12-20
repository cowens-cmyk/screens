import PresenterCore
import SwiftUI

/// The editor toolbar's Actions button: how many things this presentation
/// does as its slides go up, and the way into the panel that edits them.
struct PresentationActionsButton: View {
    let model: SlideEditorModel
    @Binding var showing: Bool

    var body: some View {
        let count = PresentationActions.count(in: model.presentation)
        Button {
            showing = true
        } label: {
            Label("Actions", systemImage: count == 0 ? "bolt" : "bolt.fill")
        }
        .overlay(alignment: .topTrailing) {
            if count > 0 {
                Text("\(count)")
                    .font(.system(size: 8, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 3)
                    .frame(minWidth: 12, minHeight: 12)
                    .background(Capsule().fill(Color.accentColor))
                    .offset(x: 7, y: -6)
                    .allowsHitTesting(false)
            }
        }
        .help(count == 0
            ? "Actions — stage display, livestream and lower thirds, timers, lighting and cameras for every slide"
            : "Actions — \(count) in this presentation: see and edit them all")
    }
}

/// Every action in the presentation in one sheet: what the presentation's
/// type runs when it goes live, the stage layout and livestream it sets for
/// itself, and slide by slide, the actions, stage layout, livestream look
/// and camera presets each slide sets. Everything here is edited in place;
/// nothing fires while editing.
struct PresentationActionsSheet: View {
    let model: SlideEditorModel
    /// Opened from a plan row: that item's own actions (its macros and
    /// Prism cue), which run when the item goes live in this plan.
    var planItem: PlanItemActionList? = nil
    /// Opened from a plan row there's no editor behind the sheet: Show in
    /// Editor opens one at the slide instead of selecting it.
    var openSlideInEditor: ((String) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var filter: PresentationActions.Category?
    @State private var everySlide = false
    @State private var editingTypeActions = false
    @State private var addingToSlideID = ""

    private var appModel: AppModel { model.appModel }
    private var presentation: Presentation { model.presentation }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Form {
                if let planItem, filter == nil { planItemSection(planItem) }
                wholePresentation
                slideSections
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            Divider()
            HStack {
                Text("Changes save as you make them and can be undone. Nothing fires while you edit.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(minWidth: 560, idealWidth: 640, minHeight: 520, idealHeight: 720)
        .sheet(isPresented: $editingTypeActions) {
            if let type = PresentationTypes.category(of: presentation) {
                SlideActionsSheet(
                    model: appModel,
                    slideName: "\(type) Presentations",
                    actions: Binding(
                        get: { PresentationTypeActions.actions(for: type, model: appModel) },
                        set: { PresentationTypeActions.set($0, for: type, model: appModel) }
                    )
                )
            }
        }
    }

    // MARK: Header

    private var header: some View {
        let counts = PresentationActions.counts(in: presentation)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Actions").font(.headline)
                Text(presentation.name).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Toggle("Every slide", isOn: $everySlide)
                    .toggleStyle(.checkbox)
                    .help("List every slide, so you can add actions to slides that have none yet")
            }
            Picker("Show", selection: $filter) {
                Text("All").tag(PresentationActions.Category?.none)
                ForEach(PresentationActions.Category.allCases) { category in
                    let count = counts[category] ?? 0
                    Text(count == 0 ? category.title : "\(category.title) (\(count))")
                        .tag(Optional(category))
                }
            }
            .pickerStyle(.menu)
            .fixedSize()
        }
        .padding(16)
    }

    // MARK: Plan item

    private func planItemSection(_ item: PlanItemActionList) -> some View {
        Section {
            ActionListEditor(model: appModel, actions: item.actions)
        } header: {
            Text("When \u{201C}\(item.name)\u{201D} goes live in this plan")
        } footer: {
            Text("These belong to the plan item, not the presentation: other plans using it don't run them.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Whole presentation

    @ViewBuilder
    private var wholePresentation: some View {
        Section {
            let type = PresentationTypes.category(of: presentation)
            LabeledContent("When it goes live") {
                HStack(spacing: 8) {
                    if let type {
                        let actions = PresentationTypeActions.actions(for: type, model: appModel)
                        Text(actions.isEmpty
                            ? "\(type): no actions"
                            : "\(type): \(actions.map { label($0) }.joined(separator: ", "))")
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.tail)
                        Button("Edit\u{2026}") { editingTypeActions = true }
                            .help("Actions every \(type) presentation runs when it goes live (Settings › Stage › Presentation Types)")
                    } else {
                        Text("No type: pick one in the inspector's Presentation section")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if filter == nil || filter == .stage {
                Picker("Stage (every slide)", selection: Binding(
                    get: { presentation.stageLayoutId ?? "" },
                    set: { model.setPresentationStageLayout($0) }
                )) {
                    Text("Follow the stage display").tag("")
                    Divider()
                    ForEach(appModel.entries(of: .confidenceLayout), id: \.id) { Text($0.name).tag($0.id) }
                }
            }
            if filter == nil || filter == .livestream {
                Picker("Livestream (every slide)", selection: Binding(
                    get: { PresentationLivestream.tag(presentation) },
                    set: { model.setLivestream($0) }
                )) {
                    Text("Follow its type").tag("")
                    Text(PresentationLivestream.fullScreenLabel).tag(PresentationLivestream.fullScreenTag)
                    Divider()
                    ForEach(appModel.entries(of: .theme), id: \.id) { Text("Lower third: \($0.name)").tag($0.id) }
                }
            }
        } header: {
            Text("This Presentation")
        }
    }

    // MARK: Slides

    @ViewBuilder
    private var slideSections: some View {
        let summaries = PresentationActions.summaries(of: presentation)
        let shown = summaries.filter { filter == nil || $0.categories.contains(filter!) }
        let listed: [(index: Int, slide: Slide)] = everySlide && filter == nil
            ? Array(presentation.slides.enumerated()).map { ($0.offset, $0.element) }
            : shown.compactMap { summary in
                presentation.slides.indices.contains(summary.index)
                    ? (summary.index, presentation.slides[summary.index]) : nil
            }

        if !everySlide || filter != nil {
            Section {
                addToSlideRow
            } header: {
                Text(shown.isEmpty
                    ? (filter == nil ? "No slide has actions yet" : "No slide has \(filter!.title.lowercased()) actions")
                    : "\(shown.count) slide\(shown.count == 1 ? "" : "s") with actions")
            }
        }

        ForEach(listed, id: \.slide.id) { entry in
            Section {
                slideRows(entry.slide)
            } header: {
                slideHeader(entry.slide, index: entry.index)
            }
        }
    }

    /// Adds the first action to a slide that has none, without listing
    /// every slide.
    private var addToSlideRow: some View {
        HStack {
            Picker("Add to slide", selection: $addingToSlideID) {
                Text("Choose\u{2026}").tag("")
                ForEach(Array(presentation.slides.enumerated()), id: \.element.id) { index, slide in
                    Text(slideTitle(slide, index: index)).tag(slide.id)
                }
            }
            Menu("Add Action\u{2026}") {
                AddActionMenuItems(model: appModel, timers: router?.timerChoices ?? []) { action in
                    guard let slide = presentation.slides.first(where: { $0.id == addingToSlideID }) else { return }
                    model.setActions((slide.actions ?? []) + [action], onSlide: slide.id)
                    filter = nil
                }
            }
            .fixedSize()
            .disabled(addingToSlideID.isEmpty)
        }
    }

    @Environment(\.actionRouter) private var router

    private func slideHeader(_ slide: Slide, index: Int) -> some View {
        HStack {
            Text(slideTitle(slide, index: index))
            Spacer()
            Menu {
                if (slide.stageLayoutId ?? "").isEmpty {
                    Button("Set Stage Layout for This Slide") {
                        model.setStageLayout(StageLayouts.audienceID, onSlide: slide.id)
                    }
                }
                if slide.streamDesign == nil {
                    Button("Set Livestream for This Slide") {
                        model.setStreamDesign(.slideLowerThird, onSlide: slide.id)
                    }
                }
                Divider()
                Button("Show in Editor") {
                    if let openSlideInEditor {
                        dismiss()
                        openSlideInEditor(slide.id)
                    } else {
                        model.selectSlide(slide.id)
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Stage layout or livestream for this slide, or show it in the editor")
        }
    }

    @ViewBuilder
    private func slideRows(_ slide: Slide) -> some View {
        if let layout = slide.stageLayoutId, !layout.isEmpty {
            HStack {
                Picker("Stage", selection: Binding(
                    get: { slide.stageLayoutId ?? "" },
                    set: { model.setStageLayout($0, onSlide: slide.id) }
                )) {
                    Text(StageWording.audience).tag(StageLayouts.audienceID)
                    Divider()
                    ForEach(appModel.entries(of: .confidenceLayout), id: \.id) { Text($0.name).tag($0.id) }
                    if layout != StageLayouts.audienceID,
                       !appModel.entries(of: .confidenceLayout).contains(where: { $0.id == layout }) {
                        Text("Missing layout").tag(layout)
                    }
                }
                removeButton("Stop setting the stage layout on this slide") {
                    model.setStageLayout(nil, onSlide: slide.id)
                }
            }
        }
        if let design = slide.streamDesign {
            HStack {
                LabeledContent("Livestream") {
                    Menu(streamLabel(design)) {
                        Button(StreamWording.lowerThird) { model.setStreamDesign(.slideLowerThird, onSlide: slide.id) }
                        Button(StreamWording.fullScreen) { model.setStreamDesign(.slideFullScreen, onSlide: slide.id) }
                        Button(StreamWording.nothing) { model.setStreamDesign(.slideNothing, onSlide: slide.id) }
                        Divider()
                        ForEach(LowerThirdChoices.themes(appModel)) { theme in
                            Menu(theme.name) {
                                ForEach(theme.thirds, id: \.id) { third in
                                    Button(third.name) {
                                        model.setStreamDesign(
                                            StreamDesign(category: "", mode: .design, themeId: theme.id, slideId: third.id),
                                            onSlide: slide.id)
                                    }
                                }
                            }
                        }
                    }
                    .fixedSize()
                }
                removeButton("Follow the presentation's livestream again") {
                    model.setStreamDesign(nil, onSlide: slide.id)
                }
            }
        }
        ForEach(cameraShots(slide), id: \.inputID) { shot in
            let name = VideoInputInventory.shared.entry(id: shot.inputID)?.name
            LabeledContent(name ?? "Camera") {
                TextField("", value: Binding(
                    get: { shot.preset },
                    set: { model.setCameraPreset($0, inputID: shot.inputID, cameraName: name, onSlide: slide.id) }
                ), format: .number, prompt: Text("No preset"))
                    .multilineTextAlignment(.trailing)
                    .frame(width: 80)
            }
            .help("The camera moves to this preset before the slide goes up. Empty shows it where it is.")
        }
        ActionListEditor(model: appModel, actions: Binding(
            get: { presentation.slides.first { $0.id == slide.id }?.actions ?? [] },
            set: { model.setActions($0, onSlide: slide.id) }
        ))
    }

    private func removeButton(_ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "minus.circle").foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: Labels

    /// One row per camera on the slide.
    private func cameraShots(_ slide: Slide) -> [CameraSlides.Shot] {
        var seen: Set<String> = []
        return CameraSlides.shots(on: slide).filter { seen.insert($0.inputID).inserted }
    }

    private func slideTitle(_ slide: Slide, index: Int) -> String {
        let name = slide.name.isEmpty ? "Slide" : slide.name
        let section = slide.sectionId.flatMap { id in presentation.sections?.first { $0.id == id }?.name }
        if let section, !section.isEmpty, section != name { return "\(index + 1). \(section) · \(name)" }
        return "\(index + 1). \(name)"
    }

    private func label(_ action: SlideAction) -> String {
        slideActionLabel(action, model: appModel, timers: router?.timerChoices ?? [])
    }

    private func streamLabel(_ design: StreamDesign) -> String {
        ActionWording.stream(design, model: appModel)
    }
}

/// How the Actions panel and a plan row's hover summary word what a slide
/// sets.
@MainActor
enum ActionWording {
    static func stream(_ design: StreamDesign, model appModel: AppModel) -> String {
        if let image = design.lowerThirdImageID {
            return appModel.media(image)?.name ?? "Lower-Third Image"
        }
        switch design.mode {
        case .clear: return StreamWording.nothing
        case .audience: return StreamWording.fullScreen
        case .design where design.isThemeLowerThird: return StreamWording.lowerThird
        case .design:
            let theme = LowerThirdChoices.themes(appModel).first { $0.id == design.themeId }
            let third = theme?.thirds.first { $0.id == design.slideId }
            return [theme?.name, third?.name].compactMap { $0 }.joined(separator: " › ")
        }
    }

    static func stageLayout(_ id: String, model: AppModel) -> String {
        id == StageLayouts.audienceID ? "Audience Screen" : (model.entry(id)?.name ?? "Missing layout")
    }

    static func camera(_ shot: CameraSlides.Shot) -> String {
        let name = VideoInputInventory.shared.entry(id: shot.inputID)?.name ?? "Camera"
        return shot.preset.map { "\(name) to preset \($0)" } ?? name
    }
}

/// A presentation type's go-live actions, shared by Settings › Stage ›
/// Presentation Types and the Actions panel.
@MainActor
enum PresentationTypeActions {
    static func actions(for category: String, model: AppModel) -> [SlideAction] {
        model.slideBuilding.presentationTypeRules?
            .first { $0.category == category }?.actions ?? []
    }

    static func set(_ actions: [SlideAction], for category: String, model: AppModel) {
        model.updateSlideBuilding { settings in
            var rules = settings.presentationTypeRules ?? []
            rules.removeAll { $0.category == category }
            if !actions.isEmpty { rules.append(PresentationTypeRule(category: category, actions: actions)) }
            settings.presentationTypeRules = rules.isEmpty ? nil : rules
        }
    }
}
