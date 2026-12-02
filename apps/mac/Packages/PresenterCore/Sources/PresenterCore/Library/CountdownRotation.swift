import Foundation

/// The countdown video a new plan gets when nobody has picked one: one of the
/// videos in Media › Countdowns, at random, and a Christmas one from
/// December 1 to 24 (any pack in Countdowns with "Christmas" in its name).
/// Christmas countdowns stay out of the rest of the year, and a Mother's Day
/// pack is used only for a plan on Mother's Day (the second Sunday of May).
///
/// "At random" is worked out from the plan's id, so every Mac picks the same
/// video for a plan and two Macs never fight over it. Videos the plans
/// around it already use are passed over while others are left.
public enum CountdownRotation {
    public struct Video: Equatable, Sendable {
        public var id: String
        public var folder: String?
        /// Measured to have no sound: passed over while others are left.
        public var silent: Bool

        public init(id: String, folder: String?, silent: Bool = false) {
            self.id = id
            self.folder = folder
            self.silent = silent
        }
    }

    /// December 1 to 24 of the plan's day ("2026-12-06").
    public static func isChristmasSeason(_ day: String) -> Bool {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count >= 3 else { return false }
        return parts[1] == 12 && (1 ... 24).contains(parts[2])
    }

    /// A video in a Countdowns pack named for Christmas.
    public static func isChristmas(_ video: Video) -> Bool {
        BackgroundPacks.pack(ofFolder: video.folder)?.localizedCaseInsensitiveContains("christmas") == true
    }

    /// A video in a Countdowns pack named for Mother's Day.
    public static func isMothersDay(_ video: Video) -> Bool {
        guard let pack = BackgroundPacks.pack(ofFolder: video.folder) else { return false }
        return pack.lowercased().filter(\.isLetter).contains("mothersday")
    }

    /// The second Sunday of May.
    public static func isMothersDay(_ day: String) -> Bool {
        let parts = day.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, parts[1] == 5, (8 ... 14).contains(parts[2]) else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: DateComponents(year: parts[0], month: 5, day: parts[2])) else { return false }
        return calendar.component(.weekday, from: date) == 1
    }

    /// A video kept for one day or season of the year.
    static func isSeasonal(_ video: Video) -> Bool { isChristmas(video) || isMothersDay(video) }

    /// The videos a plan on `day` picks from: the Christmas ones in the
    /// season (all of them if there are none), the others the rest of the
    /// year (all of them if every one is Christmas).
    public static func pool(_ videos: [Video], day: String) -> [Video] {
        let countdowns = videos.filter { ServiceCountdown.isCountdownFolder($0.folder) }
        let christmas = countdowns.filter { isChristmas($0) }
        if isChristmasSeason(day), !christmas.isEmpty { return christmas }
        let mothers = countdowns.filter { isMothersDay($0) }
        if isMothersDay(day), !mothers.isEmpty { return mothers }
        let rest = countdowns.filter { !isSeasonal($0) }
        return rest.isEmpty ? countdowns : rest
    }

    /// The video for the plan; nil when Countdowns has none. `recent` are
    /// the videos the plans around it use.
    public static func pick(planID: String, day: String, videos: [Video], recent: Set<String> = []) -> String? {
        let all = pool(videos, day: day)
        let heard = all.filter { !$0.silent }
        let pool = (heard.isEmpty ? all : heard).map(\.id).sorted()
        guard !pool.isEmpty else { return nil }
        let fresh = pool.filter { !recent.contains($0) }
        let choices = fresh.isEmpty ? pool : fresh
        return choices[Int(stableHash(planID + "|" + day) % UInt64(choices.count))]
    }

    /// FNV-1a: the same on every Mac and every launch, unlike hashValue.
    static func stableHash(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return hash
    }

    /// The countdown videos of the plans within `days` either side of this
    /// one (itself left out), so the same one doesn't come round two weeks
    /// running.
    public static func recentVideos(around plan: Service, in plans: [Service], days: Int = 28) -> Set<String> {
        guard let day = dayNumber(plan.serviceDate) else { return [] }
        return Set(plans.compactMap { other -> String? in
            guard other.id != plan.id, other.isTemplate != true,
                  let otherDay = dayNumber(other.serviceDate), abs(otherDay - day) <= days,
                  let video = ServiceCountdown.item(in: other)?.refId, !video.isEmpty
            else { return nil }
            return video
        })
    }

    /// "2026-12-06" as a count of days, for telling how far apart two are.
    static func dayNumber(_ day: String) -> Int? {
        let parts = day.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return nil }
        return Int(date.timeIntervalSince1970 / 86_400)
    }

    /// How many days ahead a plan gets its video: a week, so countdowns
    /// added in the meantime (a new Christmas one) still come round.
    public static let daysAhead = 7

    /// The countdown item to give a video now: an upcoming plan (not a
    /// template) within a week whose countdown has none.
    public static func needsVideo(_ plan: Service, today: String) -> String? {
        guard plan.isTemplate != true, plan.serviceDate >= today,
              let start = dayNumber(today), let day = dayNumber(plan.serviceDate), day - start <= daysAhead,
              let item = ServiceCountdown.item(in: plan), item.refId.isEmpty
        else { return nil }
        return item.id
    }
}
