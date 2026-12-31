import Foundation
import Testing
@testable import TrackerDomain

/// A meal has a day and a name. The hour behind it only keeps the entries of a day in order.
@Suite struct MealSlotTests {
    private let calendar = ReportingCalendar(zoneID: "Europe/Kyiv")

    private func hour(_ slot: MealSlot, _ iso: String, isPlan: Bool = false, now: String) -> String {
        calendar.localTime(of: slot.instant(on: day(iso), isPlan: isPlan, now: at("2026-12-28", now, calendar), in: calendar)).text
    }

    @Test func whatWasEatenTodayNeverLiesAhead() {
        #expect(hour(.dinner, "2026-12-28", now: "12:30") == "12:30")
        #expect(hour(.breakfast, "2026-12-28", now: "12:30") == "09:00")
        #expect(hour(.lunch, "2026-12-28", now: "12:30") == "12:30")
    }

    @Test func plansAndOtherDaysGetTheUsualHour() {
        #expect(hour(.dinner, "2026-12-28", isPlan: true, now: "12:30") == "19:00")
        #expect(hour(.dinner, "2026-12-27", now: "12:30") == "19:00")
        #expect(hour(.breakfast, "2026-12-29", isPlan: true, now: "23:50") == "09:00")
    }

    /// Breakfast, lunch, snack and dinner of a past day stand in this order.
    @Test func mealsOfADayStandInTheirOrder() {
        let order = MealSlot.allCases.sorted { hour($0, "2026-12-27", now: "12:30") < hour($1, "2026-12-27", now: "12:30") }
        #expect(order == [.breakfast, .lunch, .snack, .dinner])
    }

    /// The clock jumps from 3:00 to 4:00 that night, which must not move a meal to another day.
    @Test func theDayStaysOnAClockChange() {
        for slot in MealSlot.allCases {
            let instant = slot.instant(on: day("2026-03-29"), isPlan: false, now: at("2026-12-28", "12:00", calendar), in: calendar)
            #expect(calendar.localDate(of: instant).iso == "2026-03-29")
        }
    }
}
