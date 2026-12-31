import Foundation
import TrackerDomain

/// Typed weights together with the ones Apple Health has, and the trend of both.
nonisolated struct WeightContent: Sendable {
    struct Item: Sendable, Identifiable {
        let entry: WeightEntry
        /// Set for entries of the diary itself. Only those can be deleted here.
        let stored: Versioned<WeightEntry>?
        var id: UUID { entry.id }
    }

    /// Newest first.
    let items: [Item]
    let trend: WeightTrend
    let goal: Rational?

    static func load(
        health: [WeightEntry], today: LocalDate, calendar: ReportingCalendar, from store: StoreEngine
    ) throws -> WeightContent {
        let stored = try store.fetch(WeightEntry.self)
        let items = stored.map { Item(entry: $0.value, stored: $0) } + health.map { Item(entry: $0, stored: nil) }
        return WeightContent(
            items: items.sorted { ($0.entry.instant, $0.id.uuidString) > ($1.entry.instant, $1.id.uuidString) },
            trend: WeightTrend(entries: items.map(\.entry), calendar: calendar),
            goal: try GoalBook.load(from: store).dailyTarget(.weight, on: today)?.value
        )
    }
}

/// How far back the chart looks.
nonisolated enum WeightPeriod: Int, CaseIterable, Identifiable {
    case month = 30, quarter = 90, year = 365
    var id: Int { rawValue }

    func range(endingOn day: LocalDate) -> DayRange {
        DayRange(start: day.adding(days: 1 - rawValue), end: day.adding(days: 1))
    }

    /// The mean of the first day on the chart needs the days before it as well.
    func rangeToRead(endingOn day: LocalDate) -> DayRange {
        let drawn = range(endingOn: day)
        return DayRange(start: drawn.start.adding(days: 1 - WeightTrend.windowDays), end: drawn.end)
    }
}

extension MassDisplayUnit {
    /// The pound is exact by definition.
    nonisolated var kilogramsPerUnit: Rational { self == .metric ? 1 : "0.45359237" }
    var weightName: String { tr(self == .metric ? "common.unit.kg" : "common.unit.lb") }
}
