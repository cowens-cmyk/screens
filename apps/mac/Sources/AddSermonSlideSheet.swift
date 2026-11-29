import PresenterCore
import SwiftUI

/// Sermon Slide…: a point, a passage or a point with its verse added to a
/// message after the notes are in, laid out by the message's series theme
/// like every other slide of it (the LED wall's design, its lower third and
/// its side TVs version come with it). A passage's words come from the
/// Bible, split into as many slides as it needs.
struct AddSermonSlideSheet: View {
    let model: AppModel
    let presentationID: String
    let afterSlideID: String?

    @Environment(\.dismiss) private var dismiss
    @State private var kind: SermonOutline.Kind = .point
    @State private var label = ""
    @State private var text = ""
    @State private var reference = ""
    @State private var adding = false
    @State private var problem: String?

    private var needsText: Bool { kind == .point || kind == .pointScripture || kind == .title }
    private var needsReference: Bool { kind == .scripture || kind == .pointScripture }
    private var ready: Bool {
        (!needsText || !text.trimmingCharacters(in: .whitespaces).isEmpty)
            && (!needsReference || !reference.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Sermon Slide").font(.headline)
            Form {
                Picker("Kind", selection: $kind) {
                    Text("Point").tag(SermonOutline.Kind.point)
                    Text("Scripture").tag(SermonOutline.Kind.scripture)
                    Text("Point + Scripture").tag(SermonOutline.Kind.pointScripture)
                    Text("Title").tag(SermonOutline.Kind.title)
                }
                .pickerStyle(.segmented)
                if kind == .point {
                    TextField("Label (optional)", text: $label, prompt: Text("Point 1"))
                }
                if needsText {
                    TextField(kind == .title ? "Title" : "Point", text: $text, axis: .vertical)
                        .lineLimit(1...3)
                }
                if needsReference {
                    TextField("Reference", text: $reference, prompt: Text("Genesis 46:3-4"))
                }
                if kind == .title {
                    TextField("Line under it (optional)", text: $reference, prompt: Text("Series name"))
                }
            }
            .formStyle(.grouped)
            Text(needsReference
                 ? "The verses come from the Bible in Screens' translation. A long passage gets as many slides as it needs, never splitting a verse."
                 : "Laid out by the message's series theme: the LED wall, the livestream lower third and the side TVs.")
                .font(.caption).foregroundStyle(.secondary)
            if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button(adding ? "Adding…" : "Add Slide") { Task { await add() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!ready || adding)
            }
        }
        .padding(16)
        .frame(width: 480)
        .onChange(of: kind) { _, _ in problem = nil }
    }

    private func add() async {
        adding = true
        defer { adding = false }
        guard let presentation = model.presentation(presentationID) else { return }
        let item = SermonOutline.Item(
            kind: kind, text: text.trimmingCharacters(in: .whitespacesAndNewlines),
            reference: reference.trimmingCharacters(in: .whitespaces), label: label.trimmingCharacters(in: .whitespaces))
        let slides = await SermonSlides.build(SermonOutline(title: "", slides: [item]), theme: model.theme(presentation.themeId))
        // A passage the Bible couldn't find comes back as an empty verse.
        if needsReference, slides.allSatisfy({ slide in
            slide.objects.first { $0.name == "Verse" }?.text.trimmingCharacters(in: .whitespaces).isEmpty ?? true
        }) {
            problem = "Couldn't find \u{201C}\(item.reference)\u{201D} in the Bible. Check the reference (like Genesis 46:3-4)."
            return
        }
        var after = afterSlideID ?? presentation.slides.last?.id
        let section = afterSlideID.flatMap { id in presentation.slides.first { $0.id == id }?.sectionId }
        for var slide in slides {
            slide.sectionId = section
            model.insertSlide(presentationID, slide: slide, afterSlideID: after)
            after = slide.id
        }
        dismiss()
    }
}
