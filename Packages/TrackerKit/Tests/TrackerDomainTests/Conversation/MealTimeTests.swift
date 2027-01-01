import Foundation
import Testing
@testable import TrackerDomain

/// Dishes from a menu and usual meals get their day and meal from the words that chose them.
@Suite struct MealTimeTests {
    private func dated(_ text: String, now: Date, on selected: String = "2026-12-21") -> (meal: MealEntry, isPlan: Bool)? {
        Sample.meal([], at: now, slot: .suggested(for: kyiv.localTime(of: now)), state: .proposed)
            .dated(by: text, now: now, calendar: kyiv, selectedDay: day(selected))
    }

    @Test(arguments: [
        ("порахуй як обід тільки скляну курку всю порцію", "20:30", "2026-12-21", MealSlot.lunch, false),
        ("порахуй скляну курку, вчора на обід", "20:30", "2026-12-20", .lunch, false),
        ("count the chicken, yesterday for lunch", "20:30", "2026-12-20", .lunch, false),
        ("підбери вечерю", "14:00", "2026-12-21", .dinner, true),
        ("підбери вечерю", "19:00", "2026-12-21", .dinner, false),
        ("що з'їсти завтра на сніданок?", "14:00", "2026-12-22", .breakfast, true),
        // Only the day was said, so the meal stays the one of the moment.
        ("це було вчора", "14:00", "2026-12-20", .lunch, false),
    ])
    func theWordsSayWhen(_ text: String, _ time: String, _ date: String, _ slot: MealSlot, _ isPlan: Bool) throws {
        let said = try #require(dated(text, now: at("2026-12-21", time)))
        #expect(kyiv.localDate(of: said.meal.instant) == day(date) && said.meal.slot == slot && said.isPlan == isPlan)
        #expect(said.isPlan || said.meal.instant <= at("2026-12-21", time))
    }

    @Test func wordsWithoutATimeChangeNothing() {
        #expect(dated("порахуй скляну курку", now: at("2026-12-21", "20:30")) == nil)
    }
}

/// The diary counts in Kyiv, and the person is in New York, where it is one o'clock.
@Suite struct TravelTests {
    @Test func theMealIsTheOneOfTheClockOutside() {
        let now = at("2026-12-21", "20:00")
        func slot(in zoneID: String?) -> MealSlot? {
            let context = ConversationContext(now: now, calendar: kyiv, language: .ukrainian, selectedDay: day("2026-12-21"), zoneID: zoneID)
            guard case .entries(let entries) = ConversationEngine(context).reply(to: ConversationMessage(text: "рис 200 г")) else { return nil }
            return entries.first?.meal.slot
        }
        #expect(slot(in: "America/New_York") == .lunch && slot(in: nil) == .dinner)
    }
}
