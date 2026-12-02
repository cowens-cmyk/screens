import Foundation

/// The shape every plan of a kind has, filled in by Screens when Shepherd's
/// plan doesn't give it: a Hope Students night's timed headers and items,
/// and a Sunday's sections. Everything here is worked out from the plan, so
/// applying it again changes nothing and two Macs agree.
public enum PlanSkeletons {

    // MARK: Hope Students

    /// Items this makes start with this, then the plan, then their part.
    public static let studentsPrefix = "students-skeleton-"

    /// A Hope Students night as the Nov 18, 2026 plan ran it.
    enum StudentsPart: String, CaseIterable {
        case doorsOpen, hangTime, countdownHeader, gameHeader, game, worshipHeader,
             messageHeader, message, closingHeader, breakoutHeader, breakout, dismiss

        var name: String {
            switch self {
            case .doorsOpen: "6:00 PM - DOORS OPEN"
            case .hangTime: "Students Hang Time"
            case .countdownHeader: "6:30 PM - START COUNTDOWN"
            case .gameHeader: "6:35 PM - WELCOME/GAME"
            case .game: "Game"
            case .worshipHeader: "6:55 PM - WORSHIP"
            case .messageHeader: "7:15 PM - MESSAGE"
            case .message: "Message"
            case .closingHeader: "7:40 PM - CLOSING SONG"
            case .breakoutHeader: "7:50 PM - BREAKOUT GROUPS"
            case .breakout: "Breakout Groups"
            case .dismiss: "8:30 PM - DISMISS STUDENTS"
            }
        }

        var isHeader: Bool {
            switch self {
            case .hangTime, .game, .message, .breakout: false
            default: true
            }
        }
    }

    static func studentsID(_ part: StudentsPart, planID: String) -> String {
        studentsPrefix + planID + "-" + part.rawValue
    }

    /// Shepherd planned the night itself: it gave the plan items other
    /// than songs (headers, Game TBD, Message). Then its plan is the one used.
    public static func shepherdPlannedNight(_ service: Service) -> Bool {
        service.items.contains { $0.mxuSourceItemId != nil && $0.mxuKind != "song" }
    }

    /// A Hope Students plan laid out as a students night: the timed headers,
    /// Students Hang Time, the countdown, Game, the songs (all but the last
    /// under Worship, the last under Closing Song once there are three),
    /// the Transition and Message, and Breakout Groups. Items it doesn't
    /// know stay, before Dismiss. Items it made before keep what was linked
    /// to them since. When Shepherd planned the night, the items it made go
    /// and Shepherd's stand. Nil when nothing changes.
    public static func studentsNight(_ service: Service, planID: String) -> Service? {
        var plan = service
        let mine = { (item: ServiceItem) in item.id.hasPrefix(studentsPrefix) }
        if shepherdPlannedNight(service) {
            plan.items.removeAll(where: mine)
            return plan.items == service.items ? nil : plan
        }
        let existing = Dictionary(service.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func part(_ part: StudentsPart) -> ServiceItem {
            let id = studentsID(part, planID: planID)
            if let kept = existing[id] { return kept }
            return ServiceItem(id: id, itemKind: part.isHeader ? .header : .info, name: part.name, refId: "")
        }
        let others = service.items.filter { !mine($0) }
        let countdown = others.filter { $0.isCountdown == true }
        let transition = others.filter { $0.isTransition == true }
        let songs = others.filter { $0.mxuSongTitle != nil || $0.mxuKind == "song" }
        let placed = Set((countdown + transition + songs).map(\.id))
        let rest = others.filter { !placed.contains($0.id) }
        let worship = songs.count >= 3 ? Array(songs.dropLast()) : songs
        let closing = songs.count >= 3 ? [songs[songs.count - 1]] : []

        var items: [ServiceItem] = [part(.doorsOpen), part(.hangTime), part(.countdownHeader)]
        items += countdown
        items += [part(.gameHeader), part(.game), part(.worshipHeader)]
        items += worship
        items += [part(.messageHeader)]
        items += transition
        items += [part(.message), part(.closingHeader)]
        items += closing
        items += [part(.breakoutHeader), part(.breakout)]
        items += rest
        items += [part(.dismiss)]
        plan.items = items
        return plan.items == service.items ? nil : plan
    }

    /// Whether Hope Students meets on `day` ("2026-12-09"): every Wednesday
    /// (hopejc.org/ministries/students: "Every Wed 6:30 – 8:30pm") except a
    /// day the students calendar takes up with something else: an all-day
    /// or several-day event (Fuge Camp, a retreat), or one that says there's
    /// no Hope Students that night ("No Hope Students", "cancelled").
    public static func studentsMeet(on day: String, events: [WebsiteEvent], offDays: Set<String> = []) -> Bool {
        guard weekday(of: day) == 4 else { return false }
        // Wednesdays marked off in Screens (Settings › Website).
        if offDays.contains(String(day.prefix(10))) { return false }
        for event in events {
            let start = event.startDate, end = event.endDate ?? event.startDate
            guard start <= day, day <= end else { continue }
            let title = event.title.lowercased()
            let saysOff = title.contains("no hope students") || title.contains("no students")
                || title.contains("no youth") || title.contains("cancel") || title.contains("no service")
            if saysOff { return false }
            if event.cancelled { continue }
            if event.allDay || end > start { return false }
        }
        return true
    }

    /// 1 is Sunday, as Calendar counts.
    static func weekday(of day: String) -> Int? {
        let parts = day.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return nil }
        return calendar.component(.weekday, from: date)
    }

    // MARK: Sunday

    public static let sundayPrefix = "sunday-section-"

    /// A Sunday plan with its sections when Shepherd's plan has no headers
    /// of its own: COUNTDOWN over the countdown, OPENING SONG over the first
    /// song, WORSHIP over the second, MESSAGE over the Transition (or the
    /// message), CLOSING SONG over the first song after it. A Countdown item
    /// Shepherd lists beside the plan's own is hidden, so it shows once. Nil
    /// when nothing changes.
    public static func sundaySections(_ service: Service) -> Service? {
        var plan = service
        var items = service.items.filter { !$0.id.hasPrefix(sundayPrefix) }
        let shepherdHeaders = items.contains { $0.itemKind == .header }
        if !shepherdHeaders {
            func index(_ test: (ServiceItem) -> Bool) -> Int? { items.firstIndex(where: test) }
            let message = index { $0.isTransition == true }
                ?? index { $0.itemKind != .header && $0.name.lowercased().filter(\.isLetter) == "message" }
                ?? PlanMessage.plannedItemIndex(in: Service(id: "", name: "", serviceDate: "", items: items))
            let isSong = { (item: ServiceItem) in item.mxuSongTitle != nil || item.mxuKind == "song" }
            let before = items.indices.filter { isSong(items[$0]) && $0 < (message ?? items.count) }
            let after = message.map { m in items.indices.filter { isSong(items[$0]) && $0 > m } } ?? []
            // Where a section with nothing planned in it yet goes: before
            // the Closing and the Walkout, else at the end, so a plan Shepherd
            // has barely started still shows every section in order.
            let tail = index { $0.isWalkout == true || ["closing", "close"].contains($0.name.lowercased()) }
                ?? items.count
            var marks: [(at: Int, rank: Int, key: String, name: String)] = []
            if let countdown = index({ $0.isCountdown == true }) { marks.append((countdown, 0, "countdown", "COUNTDOWN")) }
            marks.append((before.first ?? message ?? tail, 1, "opening", "OPENING SONG"))
            marks.append((before.count > 1 ? before[1] : (message ?? tail), 2, "worship", "WORSHIP"))
            marks.append((message ?? tail, 3, "message", "MESSAGE"))
            marks.append((after.first ?? tail, 4, "closing", "CLOSING SONG"))
            for mark in marks.sorted(by: { ($0.at, $0.rank) > ($1.at, $1.rank) }) {
                items.insert(
                    ServiceItem(id: sundayPrefix + service.id + "-" + mark.key, itemKind: .header, name: mark.name, refId: ""),
                    at: mark.at)
            }
        }
        if items.contains(where: { $0.isCountdown == true }) {
            for i in items.indices where items[i].isCountdown != true && items[i].itemKind == .info
                && items[i].refId.isEmpty && ServiceCountdown.looksLikeCountdown(items[i].name)
                && items[i].hiddenInPresenter != true {
                items[i].hiddenInPresenter = true
            }
        }
        plan.items = items
        return plan.items == service.items ? nil : plan
    }
}
