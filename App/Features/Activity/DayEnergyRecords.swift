import Foundation
import TrackerDomain

/// What the diary itself knows about one day. Health totals join it when a screen is drawn, because they change on
/// their own schedule.
nonisolated struct DayEnergyRecords: Sendable {
    let day: LocalDate
    private let input: ReportInput

    @MainActor static func load(_ day: LocalDate, in app: AppModel) async throws -> DayEnergyRecords {
        let preferences = app.preferences, now = app.clock.now
        return try await app.load { try DayEnergyRecords(day, preferences: preferences, now: now, from: $0) }
    }

    private init(_ day: LocalDate, preferences: Preferences, now: Date, from store: StoreEngine) throws {
        let range = DayRange(day: day), calendar = preferences.calendar
        let supplements = SupplementIntake(
            range: range, calendar: calendar, ledger: try DoseLedger.load(range, calendar: calendar, from: store),
            products: try store.fetch(MedicationProduct.self).map(\.value), now: now
        )
        self.day = day
        input = ReportInput(
            meals: try store.fetch(MealEntry.self, RecordQuery(instants: calendar.interval(of: range))).map(\.value),
            reviews: try store.fetch(DayReview.self, RecordQuery(days: range)).map(\.value),
            goals: try GoalBook.load(from: store), supplements: supplements.days, expenditure: preferences.expenditure,
            profile: preferences.profile
        )
    }

    /// The day report the week and the month are built from as well, so their numbers always agree.
    @MainActor func report(in app: AppModel) -> Report {
        var input = input
        input.activity = [app.health.activity?[day]].compactMap(\.self)
        input.workouts = app.health.activity?.workouts ?? []
        return ReportEngine(calendar: app.calendar, clock: app.clock).report(.day, containing: day, from: input)
    }

    /// Calories declared by supplements. They are part of what counts as eaten.
    var supplementEnergy: Rational? { input.supplements[day]?[.energy]?.knownValue }
}
