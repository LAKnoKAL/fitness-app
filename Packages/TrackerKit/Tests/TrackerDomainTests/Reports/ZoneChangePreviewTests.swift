import Foundation
import Testing
@testable import TrackerDomain

@Suite struct ZoneChangePreviewTests {
    @Test func onlyRecordsNearMidnightMove() {
        let london = ReportingCalendar(zoneID: "Europe/London")
        func meal(_ iso: String, _ time: String, _ state: MealState = .consumed) -> MealEntry {
            Sample.meal([MealComponent(food: Sample.fish, quantity: EnteredQuantity(100, .gram))], at: at(iso, time), state: state)
        }
        let late = meal("2026-12-21", "01:30"), noon = meal("2026-12-21", "12:00"), gone = meal("2026-12-21", "00:30", .voided)
        let weight = WeightEntry(kilograms: 80, instant: at("2026-12-23", "00:10"), zoneID: "Europe/Kyiv")
        let preview = ZoneChangePreview(meals: [noon, late, gone], weights: [weight], from: kyiv, to: london)
        #expect(preview.moves.map(\.record) == [late.key, weight.key])
        #expect(preview.moves[0].from == day("2026-12-21") && preview.moves[0].to == day("2026-12-20"))
        #expect(preview.days == ["2026-12-20", "2026-12-21", "2026-12-22", "2026-12-23"].map(day))
        #expect(ZoneChangePreview(meals: [late, noon], weights: [weight], from: kyiv, to: kyiv).moves.isEmpty)
    }

    /// The preview has to agree with what the reports show after the change.
    @Test func thePreviewMatchesTheReports() {
        var random = ReportRandom(seed: 17)
        let diary = ReportDiary.random(around: day("2026-12-20"), using: &random)
        var moved = diary
        moved.calendar = ReportingCalendar(zoneID: "America/New_York")
        let preview = ZoneChangePreview(meals: diary.input.meals, weights: [], from: diary.calendar, to: moved.calendar)
        #expect(!preview.moves.isEmpty)
        let touched = Set(preview.days)
        for offset in -30 ... -2 {
            let date = day("2026-12-20").adding(days: offset)
            let before = diary.report(.day, date.iso).days[0].intake, after = moved.report(.day, date.iso).days[0].intake
            let isSame = (before.consumed + before.planned).map(\.id) == (after.consumed + after.planned).map(\.id)
            #expect(isSame == !touched.contains(date), "\(date)")
        }
    }
}
