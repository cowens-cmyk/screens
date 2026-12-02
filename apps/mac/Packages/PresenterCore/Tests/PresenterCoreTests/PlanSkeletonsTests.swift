import Foundation
import Testing
@testable import PresenterCore

struct PlanSkeletonsTests {
    func song(_ name: String, src: String? = "s-" + UUID().uuidString) -> ServiceItem {
        var item = ServiceItem(id: "song-\(name)", itemKind: .presentation, name: name, refId: "ref-\(name)")
        item.mxuSongTitle = name
        item.mxuKind = "song"
        item.mxuSourceItemId = src
        return item
    }
    var countdown: ServiceItem {
        var item = ServiceItem(id: "cd", itemKind: .media, name: "Countdown", refId: "video")
        item.isCountdown = true
        return item
    }

    @Test func anEmptyWednesdayBecomesAStudentsNight() throws {
        let plan = Service(id: "p", name: "Dec 2", serviceDate: "2026-12-02", items: [countdown])
        let night = try #require(PlanSkeletons.studentsNight(plan, planID: "abc"))
        #expect(night.items.map(\.name) == [
            "6:00 PM - DOORS OPEN", "Students Hang Time", "6:30 PM - START COUNTDOWN", "Countdown",
            "6:35 PM - WELCOME/GAME", "Game", "6:55 PM - WORSHIP", "7:15 PM - MESSAGE", "Message",
            "7:40 PM - CLOSING SONG", "7:50 PM - BREAKOUT GROUPS", "Breakout Groups", "8:30 PM - DISMISS STUDENTS",
        ])
        #expect(night.items[3].refId == "video", "the countdown's video stays")
        #expect(PlanSkeletons.studentsNight(night, planID: "abc") == nil, "applied again, nothing changes")
        // Hang Time, Game, Message, Breakout are what StudentsNight links.
        #expect(night.items.compactMap(StudentsNight.role(of:)).count == 4)
    }

    @Test func songsGoUnderWorshipAndTheLastUnderClosing() throws {
        let plan = Service(id: "p", name: "", serviceDate: "2026-12-02",
                           items: [countdown, song("A"), song("B"), song("C")])
        let night = try #require(PlanSkeletons.studentsNight(plan, planID: "abc"))
        let names = night.items.map(\.name)
        let worship = try #require(names.firstIndex(of: "6:55 PM - WORSHIP"))
        let message = try #require(names.firstIndex(of: "7:15 PM - MESSAGE"))
        let closing = try #require(names.firstIndex(of: "7:40 PM - CLOSING SONG"))
        #expect(Array(names[(worship + 1)..<message]) == ["A", "B"])
        #expect(names[closing + 1] == "C")
    }

    @Test func linksMadeSinceStayAndShepherdsOwnPlanWins() throws {
        let plan = Service(id: "p", name: "", serviceDate: "2026-12-02", items: [countdown])
        var night = try #require(PlanSkeletons.studentsNight(plan, planID: "abc"))
        let game = try #require(night.items.firstIndex { $0.name == "Game" })
        night.items[game].refId = "game-deck"
        night.items[game].itemKind = .presentation
        #expect(PlanSkeletons.studentsNight(night, planID: "abc") == nil)
        // Shepherd fills the night in itself: its items stand, ours go.
        var header = ServiceItem(id: "sh", itemKind: .header, name: "6:00 PM - DOORS OPEN", refId: "")
        header.mxuSourceItemId = "x"
        header.mxuKind = "header"
        night.items.insert(header, at: 0)
        let shepherd = try #require(PlanSkeletons.studentsNight(night, planID: "abc"))
        #expect(shepherd.items.map(\.id) == ["sh", "cd"])
    }

    @Test func wednesdaysMarkedOffInScreensHaveNoStudentsNight() {
        let off: Set<String> = ["2026-12-23", "2026-12-30"]
        #expect(!PlanSkeletons.studentsMeet(on: "2026-12-23", events: [], offDays: off))
        #expect(!PlanSkeletons.studentsMeet(on: "2026-12-30T18:30:00", events: [], offDays: off))
        #expect(PlanSkeletons.studentsMeet(on: "2026-12-16", events: [], offDays: off))
    }

    @Test func studentsMeetOnWednesdaysTheCalendarLeavesFree() {
        func event(_ title: String, _ start: String, _ end: String? = nil, allDay: Bool = false) -> WebsiteEvent {
            WebsiteEvent(slug: title, title: title, baseTitle: title, cancelled: false, startDate: start,
                         startTime: allDay ? nil : "18:30", endDate: end, endTime: nil, allDay: allDay, image: nil,
                         calendars: ["students"])
        }
        #expect(PlanSkeletons.studentsMeet(on: "2026-12-02", events: []))
        #expect(!PlanSkeletons.studentsMeet(on: "2026-12-03", events: []), "Thursday")
        #expect(!PlanSkeletons.studentsMeet(on: "2027-01-08", events: []), "a Friday plan typed Wednesday Night")
        let camp = event("Fuge Camp 2027", "2027-06-07", "2027-06-12", allDay: true)
        #expect(!PlanSkeletons.studentsMeet(on: "2027-06-09", events: [camp]))
        #expect(PlanSkeletons.studentsMeet(on: "2027-06-16", events: [camp]))
        #expect(!PlanSkeletons.studentsMeet(on: "2026-12-23", events: [event("No Hope Students — Christmas Break", "2026-12-23")]))
        #expect(PlanSkeletons.studentsMeet(on: "2026-12-09", events: [event("Hope Students Christmas Party", "2026-12-09")]))
    }

    @Test func aSundayGetsItsSections() throws {
        var pre = ServiceItem(id: "pre", itemKind: .presentation, name: "Pre-Service", refId: "pre")
        pre.isPreService = true
        var transition = ServiceItem(id: "tr", itemKind: .presentation, name: "Transition", refId: "t")
        transition.isTransition = true
        var shepherdCountdown = ServiceItem(id: "shcd", itemKind: .info, name: "Countdown", refId: "")
        shepherdCountdown.mxuSourceItemId = "y"
        let items = [pre, countdown, shepherdCountdown, song("Angels"),
                     ServiceItem(id: "ann", itemKind: .presentation, name: "Announcements", refId: "a"),
                     song("O Come"), song("He Who"), song("All Hail"), transition,
                     ServiceItem(id: "msg", itemKind: .info, name: "Message", refId: ""),
                     song("Always"), ServiceItem(id: "close", itemKind: .presentation, name: "Closing", refId: "c")]
        let plan = Service(id: "sun", name: "", serviceDate: "2026-12-06", items: items)
        let made = try #require(PlanSkeletons.sundaySections(plan))
        #expect(made.items.map(\.name) == [
            "Pre-Service", "COUNTDOWN", "Countdown", "Countdown", "OPENING SONG", "Angels", "Announcements",
            "WORSHIP", "O Come", "He Who", "All Hail", "MESSAGE", "Transition", "Message",
            "CLOSING SONG", "Always", "Closing",
        ])
        #expect(made.items.first { $0.id == "shcd" }?.hiddenInPresenter == true, "Shepherd's second Countdown is hidden")
        #expect(PlanSkeletons.sundaySections(made) == nil, "applied again, nothing changes")
        // A Sunday Shepherd has barely started still shows every section.
        var walkout = ServiceItem(id: "wo", itemKind: .presentation, name: "Walkout", refId: "w")
        walkout.isWalkout = true
        let sparse = Service(id: "s20", name: "", serviceDate: "2026-12-20", items: [pre, countdown, walkout])
        let filled = try #require(PlanSkeletons.sundaySections(sparse))
        #expect(filled.items.map(\.name) == [
            "Pre-Service", "COUNTDOWN", "Countdown", "OPENING SONG", "WORSHIP", "MESSAGE", "CLOSING SONG", "Walkout",
        ])
        #expect(PlanSkeletons.sundaySections(filled) == nil)
        // A plan Shepherd gave headers keeps Shepherd's.
        var header = ServiceItem(id: "h", itemKind: .header, name: "COUNTDOWN", refId: "")
        header.mxuSourceItemId = "z"
        let planned = Service(id: "sun", name: "", serviceDate: "", items: [header, countdown, song("A")])
        #expect(PlanSkeletons.sundaySections(planned) == nil)
    }
}
