import Foundation

/// Camera slides: one of the church's cameras filling the slide, live. A
/// slide can name a preset too, and then the camera moves there before its
/// picture goes up ("CAMERA 2 \u{B7} PRESET 5" for baptisms).
///
/// The camera is a video input (Settings \u{203A} Media & Video). Its picture is an
/// ordinary live fill, so the slide can be edited like any other: made
/// smaller, with words over it.
public enum CameraSlides {
    /// What a camera slide shows: which input, and the preset it goes to.
    public struct Shot: Equatable, Sendable {
        public var inputID: String
        public var preset: Int?

        public init(inputID: String, preset: Int? = nil) {
            self.inputID = inputID
            self.preset = preset
        }
    }

    /// Black behind, so the screen is dark rather than showing the slide
    /// underneath if the camera has no picture.
    public static func slide(
        _ shot: Shot, camera: String, width: Double = 1920, height: Double = 1080,
        id: String = UUID().uuidString
    ) -> Slide {
        let picture = SlideObject(
            id: UUID().uuidString, objectKind: .shape, name: camera, text: "",
            x: 0, y: 0, width: width, height: height,
            fill: ObjectFill(fillKind: .media, liveInputId: shot.inputID, cameraPreset: shot.preset))
        return Slide(
            id: id, name: name(camera: camera, preset: shot.preset), objects: [picture],
            backgroundFill: ObjectFill(fillKind: .solid, colorHex: "#000000FF"))
    }

    public static func name(camera: String, preset: Int?) -> String {
        let camera = camera.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return preset.map { "\(camera) \u{B7} PRESET \($0)" } ?? camera
    }

    /// The live inputs filling objects on a slide, front to back order not
    /// mattering: the first is the one its camera menu changes.
    public static func shots(on slide: Slide) -> [Shot] {
        slide.objects.compactMap { object in
            guard let fill = object.fill, fill.fillKind == .media,
                  let inputID = fill.liveInputId, !inputID.isEmpty else { return nil }
            return Shot(inputID: inputID, preset: fill.cameraPreset)
        }
    }

    /// The presets to go to before the slide goes up, one for each camera.
    public static func moves(on slide: Slide) -> [Shot] {
        var seen: Set<String> = []
        return shots(on: slide).filter { $0.preset != nil && seen.insert($0.inputID).inserted }
    }

    /// The slide on another camera or preset. `camera` and `oldCamera` are
    /// the inputs' names: a slide still named for what it showed is named
    /// for what it shows now, and one somebody named is left alone.
    public static func setting(_ shot: Shot, camera: String, oldCamera: String?, on slide: Slide) -> Slide {
        guard let old = shots(on: slide).first else { return slide }
        var slide = slide
        for index in slide.objects.indices where slide.objects[index].fill?.liveInputId == old.inputID {
            slide.objects[index].fill?.liveInputId = shot.inputID
            slide.objects[index].fill?.cameraPreset = shot.preset
            if slide.objects[index].name == oldCamera { slide.objects[index].name = camera }
        }
        if slide.name.isEmpty || oldCamera.map({ name(camera: $0, preset: old.preset) }) == slide.name {
            slide.name = name(camera: camera, preset: shot.preset)
        }
        return slide
    }
}
