import Foundation
import Testing
@testable import TrackerDomain

@Suite struct CalendarTests {
    @Test func civilDatesMatchFoundation() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        for number in stride(from: -25_567, through: 47_482, by: 1) {
            let date = LocalDate(dayNumber: number)
            #expect(date.dayNumber == number)
            if number % 97 == 0 {
                let parts = calendar.dateComponents(
                    [.year, .month, .day, .weekday], from: Date(timeIntervalSince1970: Double(number) * 86_400)
                )
                #expect(parts.year == date.year && parts.month == date.month && parts.day == date.day)
                #expect((parts.weekday! + 5) % 7 + 1 == date.weekday.rawValue)
            }
        }
    }

    @Test func rejectsImpossibleDates() {
        #expect(LocalDate(iso: "2026-02-29") == nil)
        #expect(LocalDate(iso: "2024-02-29") != nil)
        #expect(LocalDate(iso: "1900-02-29") == nil)
        #expect(LocalDate(iso: "2026-13-01") == nil)
        #expect(LocalDate(iso: "2026-1-1") == nil)
        #expect(LocalTime(text: "24:00") == nil)
        #expect(LocalTime(text: "9:05")?.text == "09:05")
    }

    @Test func monthArithmeticClips() {
        #expect(day("2026-01-31").adding(months: 1) == day("2026-02-28"))
        #expect(day("2024-01-31").adding(months: 1) == day("2024-02-29"))
        #expect(day("2026-03-31").adding(months: -1) == day("2026-02-28"))
        #expect(day("2026-01-15").adding(months: -1) == day("2025-12-15"))
        #expect(day("2026-12-31").adding(days: 1) == day("2027-01-01"))
    }

    @Test func weeksFollowTheChosenStart() {
        let monday = ReportingCalendar(zoneID: "Europe/Kyiv", weekStart: .monday)
        let saturday = ReportingCalendar(zoneID: "Europe/Kyiv", weekStart: .saturday)
        // 2026-12-27 is a Sunday.
        #expect(day("2026-12-27").weekday == .sunday)
        #expect(monday.week(containing: day("2026-12-27")).start == day("2026-12-21"))
        #expect(saturday.week(containing: day("2026-12-27")).start == day("2026-12-26"))
        #expect(saturday.week(containing: day("2026-12-25")).last == day("2026-12-25"))
        #expect(monday.month(containing: day("2024-02-10")).count == 29)
    }

    @Test func clockChangeDaysHaveTheRightLength() {
        for zone in ["Europe/Kyiv", "Europe/Berlin"] {
            let calendar = ReportingCalendar(zoneID: zone)
            func hours(_ iso: String) -> Double {
                let interval = calendar.interval(of: day(iso))
                return interval.upperBound.timeIntervalSince(interval.lowerBound) / 3600
            }
            #expect(hours("2026-03-29") == 23)
            #expect(hours("2026-10-25") == 25)
            #expect(hours("2026-06-01") == 24)
        }
    }

    @Test func everyInstantBelongsToExactlyOneDay() {
        for zone in ["Europe/Kyiv", "Europe/Berlin", "Europe/London", "America/Sao_Paulo", "Asia/Beirut",
                     "Australia/Lord_Howe", "Pacific/Apia"] {
            let calendar = ReportingCalendar(zoneID: zone)
            for start in ["2026-03-25", "2026-10-22", "2018-10-31", "2011-12-27"] {
                var date = day(start)
                for _ in 0..<8 {
                    let interval = calendar.interval(of: date)
                    // Apia skipped 2011-12-30 entirely, so that civil day has no instants.
                    if !interval.isEmpty {
                        #expect(calendar.localDate(of: interval.lowerBound) == date, "\(zone) \(date)")
                        #expect(calendar.localDate(of: interval.upperBound.addingTimeInterval(-1)) == date, "\(zone) \(date)")
                    }
                    #expect(interval.upperBound == calendar.interval(of: date.adding(days: 1)).lowerBound)
                    date = date.adding(days: 1)
                }
            }
        }
    }

    @Test func springGapUsesTheNextValidTime() {
        let berlin = TimeZone(identifier: "Europe/Berlin")!
        let gap = WallClock.resolve(day: day("2026-03-29"), time: LocalTime(text: "02:30")!, zone: berlin)
        #expect(gap.adjustment == .movedPastGap)
        #expect(ReportingCalendar(zoneID: "Europe/Berlin").localTime(of: gap.instant).text == "03:00")
        let lordHowe = TimeZone(identifier: "Australia/Lord_Howe")!
        let half = WallClock.resolve(day: day("2026-10-04"), time: LocalTime(text: "02:15")!, zone: lordHowe)
        #expect(half.adjustment == .movedPastGap)
        #expect(ReportingCalendar(zoneID: "Australia/Lord_Howe").localTime(of: half.instant).text == "02:30")
    }

    @Test func autumnRepeatUsesTheFirstOccurrence() {
        let berlin = TimeZone(identifier: "Europe/Berlin")!
        let fold = WallClock.resolve(day: day("2026-10-25"), time: LocalTime(text: "02:30")!, zone: berlin)
        #expect(fold.adjustment == .firstOfRepeated)
        // First 02:30 is still summer time, UTC+2.
        #expect(berlin.secondsFromGMT(for: fold.instant) == 7200)
        let ordinary = WallClock.resolve(day: day("2026-10-25"), time: LocalTime(text: "08:00")!, zone: berlin)
        #expect(ordinary.adjustment == .none)
    }

    @Test func ordinaryTimesRoundTrip() {
        for zone in ["Europe/Kyiv", "Europe/London", "Asia/Kathmandu", "America/St_Johns"] {
            let calendar = ReportingCalendar(zoneID: zone)
            for offset in 0..<400 {
                let date = day("2026-01-01").adding(days: offset)
                let time = LocalTime(hour: offset % 24, minute: offset * 7 % 60)!
                let resolved = WallClock.resolve(day: date, time: time, zone: calendar.zone)
                guard resolved.adjustment != .movedPastGap else { continue }
                #expect(calendar.localDate(of: resolved.instant) == date)
                #expect(calendar.localTime(of: resolved.instant) == time)
            }
        }
    }
}
