import Foundation
import PresenterCore

/// Series themes from Shepherd (PlanSeriesTheme): each upcoming Sunday plan
/// gets its series' theme with nothing done in Screens. A series new to the
/// library is built from the sermon graphic added on its Shepherd plan, the
/// same way as dropping the art on New Sermon Series (every design three
/// ways: LED wall, livestream lower third, side TVs), and named after the
/// series. A plan without a series or graphic uses the Hope Church theme.
/// A series picked by hand is never changed.
extension ShepherdSync {

    /// Graphics that couldn't be built from, not tried again until Screens
    /// is next opened.
    @MainActor private static var failedArt: Set<String> = []

    @MainActor
    func applySeriesThemes(_ plans: [ShepherdClient.PlanSummary], midweek: String, today: String, model: AppModel) async {
        let entries = model.entries(of: .theme)
        await model.themesFilled(entries.map(\.id))
        var seriesThemes: [(id: String, name: String)] = entries.compactMap { entry in
            guard let theme = model.theme(entry.id), SermonSeriesTheme.isSeries(theme) else { return nil }
            return (entry.id, theme.name)
        }
        let hopeID = entries.first { entry in model.theme(entry.id).map(HopeChurchTheme.isHope) == true }?.id
        // Plans from tomorrow on: a plan on today's date (a service day) is
        // never changed under the people running it. No new series is
        // built on a service day either: it waits for the next sync after.
        let serviceToday = model.resident.services.values.contains {
            $0.origin == ShepherdPlanSync.origin && $0.serviceDate == today
        }

        for plan in plans where !Self.isMidweek(plan.serviceType, midweek) {
            guard let service = model.resident.services.values.first(where: {
                $0.origin == ShepherdPlanSync.origin && $0.mxuPlanHexId == plan.id
            }), service.mxuSyncPaused != true, service.isTemplate != true, service.serviceDate > today
            else { continue }
            let decision = PlanSeriesTheme.decide(
                series: plan.series, artURL: Self.graphic(of: plan), current: service.sermonThemeId,
                seriesThemes: seriesThemes, hopeID: hopeID)
            switch decision {
            case .keep:
                continue
            case .use(let id):
                apply(id, to: service, model: model)
            case .build(let name, let art):
                guard !serviceToday, !Self.failedArt.contains(art) else { continue }
                do {
                    let id = try await buildSeries(name: name, art: art, model: model)
                    seriesThemes.append((id, name))
                    apply(id, to: service, model: model)
                    DiagnosticsStore.shared.note("shepherd.seriesBuilt", detail: name)
                } catch {
                    Self.failedArt.insert(art)
                    DiagnosticsStore.shared.note("shepherd.seriesBuildFailed", detail: "\(name): \(error.localizedDescription)")
                    // Until it can be built, the Hope Church theme.
                    if let hopeID, (service.sermonThemeId ?? "").isEmpty { apply(hopeID, to: service, model: model) }
                }
            }
        }
    }

    /// The series' graphic on Shepherd, else the one added on the plan
    /// (Add sermon graphic), which is where a series' art usually goes.
    static func graphic(of plan: ShepherdClient.PlanSummary) -> String? {
        [plan.seriesArtUrl, plan.artUrl].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    /// The plan's series, and its message's theme when it has one.
    @MainActor
    private func apply(_ themeID: String, to service: Service, model: AppModel) {
        let before = service.sermonThemeId ?? ""
        model.updateService(service.id) { plan in
            if (plan.sermonThemeId ?? "") == before { plan.sermonThemeId = themeID }
        }
        if let messageID = service.messagePresentationId, !messageID.isEmpty,
           let message = model.presentation(messageID),
           message.themeId.isEmpty || message.themeId == before || message.themeId == BasicTemplates.pointsThemeID {
            model.updatePresentation(messageID) { message in
                message.themeId = themeID
                for index in message.slides.indices { message.slides[index].themeId = nil }
            }
        }
        DiagnosticsStore.shared.note("shepherd.seriesApplied", detail: "\(service.name): \(model.theme(themeID)?.name ?? themeID)")
    }

    /// The series theme built from the plan's sermon graphic.
    @MainActor
    private func buildSeries(name: String, art: String, model: AppModel) async throws -> String {
        let (data, fileName) = try await client.download(art)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("shepherd-series-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent(fileName.replacingOccurrences(of: "/", with: "-"))
        try data.write(to: file)
        guard PhotoSeries.accepts([file]) else { throw NotArt() }
        let draft = try await PhotoSeries.draft(from: [file], kind: .sermonSeries, variant: 0) { _ in }
        return try await PhotoSeries.save(draft, name: name, overrides: PhotoSeriesOverrides(), model: model,
                                          imported: PhotoSeries.ImportedMedia())
    }

    private struct NotArt: LocalizedError {
        var errorDescription: String? { "The sermon graphic isn't a picture or PDF." }
    }
}
