import Foundation

/// Parts of a readable file that say more about a person than food does. Each one is chosen separately.
public enum ExportPart: String, Sendable, Hashable, CaseIterable { case doses, weight, health, notes, profile }

/// What tables and printed reports are made of. A part that was not chosen is not even read, so no number in the file
/// can give it away.
public struct ExportContent: Sendable {
    public let parts: Set<ExportPart>
    public let days: IntakeLedger
    /// What supplements add to the food of each day. `nil` when they are left out.
    public let supplements: SupplementIntake?
    /// What the person wrote about a day.
    public let dayNotes: [LocalDate: String]
    public let goals: [GoalRevision]
    public let oneOffs: [GoalOverride]
    public let weights: [WeightEntry]
    public let doses: DoseLedger?
    public let products: [MedicationProduct]
    let schedules: [ScheduleRevision]
    public let activity: [ActivityDay]
    public let workouts: [HealthWorkout]
    /// Calculated expenditure of the days that have begun, for people who asked for an estimate. Never mixed with
    /// `activity`.
    public let estimates: [LocalDate: Rational]
    public let profile: BodyProfile?
    /// Weight goal in force at the end of the period. It comes with the profile.
    public let goalWeight: GoalTarget?
    let calendar: ReportingCalendar
    let now: Date
    let overdueAfterMinutes: Int

    public var range: DayRange { days.range }
    public var productNames: [UUID: String] {
        Dictionary(products.map { ($0.id, $0.label.name) }, uniquingKeysWith: { first, _ in first })
    }
    /// What an intake without a plan is called.
    public func unplannedKind(of dose: DoseEvent) -> UnplannedKind {
        UnplannedKind(of: dose.productID, enteredAt: dose.recordedAt, schedules: schedules)
    }
    public var meals: [MealEntry] { days.days.flatMap { $0.consumed + $0.planned + $0.skipped } }

    /// Days that have totals or a note. One that has not come yet is no gap, and its plans are among the meals.
    public var startedDays: [DayIntake] {
        let today = calendar.localDate(of: now)
        return days.days.filter { $0.date <= today || !$0.consumed.isEmpty || dayNotes[$0.date] != nil }
    }

    /// `isWhole` keeps goals that start after the last record.
    public static func load(
        _ range: DayRange, isWhole: Bool = false, parts: Set<ExportPart>, calendar: ReportingCalendar, now: Date,
        preferences: Preferences, health: HealthSnapshot?, from store: StoreEngine
    ) throws -> ExportContent {
        let interval = calendar.interval(of: range), instants = RecordQuery(instants: interval)
        let started = DayRange(start: range.start, end: max(range.start, min(range.end, calendar.localDate(of: now).adding(days: 1))))
        let measured = parts.contains(.health) ? health : nil
        let doses = parts.contains(.doses) ? try DoseLedger.load(range, calendar: calendar, from: store) : nil
        let products = parts.contains(.doses) ? try store.fetch(MedicationProduct.self).map(\.value) : []
        let supplements = doses.map {
            SupplementIntake(range: range, calendar: calendar, ledger: $0, products: products, now: now)
        }
        let goals = try store.fetch(GoalRevision.self).map(\.value), oneOffs = try store.fetch(GoalOverride.self).map(\.value)
        let reviews = try store.fetch(DayReview.self, RecordQuery(days: range)).map(\.value)
        return ExportContent(
            parts: parts,
            days: IntakeLedger(
                range: range, calendar: calendar, meals: try store.fetch(MealEntry.self, instants).map(\.value),
                reviews: reviews, supplements: supplements?.days ?? [:]
            ),
            supplements: supplements,
            dayNotes: parts.contains(.notes) ? reviews.reduce(into: [:]) { $0[$1.date] = $1.note } : [:],
            // Goals of one setup share their moment. The identity keeps two exports of one diary equal.
            goals: goals.filter { parts.include($0.metric) && (isWhole || $0.effectiveFrom < range.end) }
                .sorted { ($0.effectiveFrom, $0.createdAt, $0.id.uuidString) < ($1.effectiveFrom, $1.createdAt, $1.id.uuidString) },
            oneOffs: oneOffs.filter { oneOff in
                let period = calendar.range(oneOff.period, containing: oneOff.start)
                return parts.include(oneOff.metric) && (isWhole || period.intersection(range) != nil)
            }.sorted { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) },
            weights: try weights(instants, parts, health, from: store).filter { interval.contains($0.instant) }
                .sorted { ($0.instant, $0.id.uuidString) < ($1.instant, $1.id.uuidString) },
            doses: doses, products: products,
            schedules: parts.contains(.doses) ? try store.fetch(ScheduleRevision.self).map(\.value) : [],
            activity: measured?.days.filter { range.contains($0.date) && $0.hasData } ?? [],
            workouts: measured?.workouts.filter { interval.contains($0.start) } ?? [],
            estimates: parts.contains(.health) ? started.days.reduce(into: [:]) { found, day in
                let model = ModeledExpenditure(preferences.expenditure, profile: preferences.profile, on: day)
                found[day] = model.kilocaloriesPerDay
            } : [:],
            profile: parts.contains(.profile) ? preferences.profile : nil,
            goalWeight: parts.contains(.profile)
                ? GoalBook(revisions: goals, overrides: oneOffs).dailyTarget(.weight, on: started.isEmpty ? range.start : started.last) : nil,
            calendar: calendar, now: now, overdueAfterMinutes: preferences.reminders.overdueAfterMinutes
        )
    }

    /// From the first record to the last one, plans included, and to today in any case.
    public static func wholeDiary(calendar: ReportingCalendar, now: Date, from store: StoreEngine) throws -> DayRange {
        var first = calendar.localDate(of: now), last = first
        for kind in [RecordKind.meal, .dayReview, .weight, .dose, .occurrence] {
            for record in try store.envelopes(of: kind) where ArchiveSection.accepts(record) {
                // Doses ahead are worked out from their schedule. One that was due and got no answer is a record.
                if kind == .occurrence, record.index.instant.map({ $0 > now }) != false { continue }
                for day in [record.index.day, record.index.instant.map(calendar.localDate(of:))].compactMap({ $0 }) {
                    first = min(first, day)
                    last = max(last, day)
                }
            }
        }
        return DayRange(start: first, end: last.adding(days: 1))
    }

    /// The report of a period without the parts that were not chosen. Everything is counted the way the screens do it.
    public static func report(
        _ scope: ReportScope, containing day: LocalDate, parts: Set<ExportPart>, engine: ReportEngine, preferences: Preferences,
        health: HealthSnapshot?, from store: StoreEngine
    ) throws -> Report {
        let range = engine.requiredRange(scope, containing: day), calendar = engine.calendar, now = engine.clock.now
        let instants = RecordQuery(instants: calendar.interval(of: range))
        var input = ReportInput(
            meals: try store.fetch(MealEntry.self, instants).map(\.value),
            reviews: try store.fetch(DayReview.self, RecordQuery(days: range)).map(\.value),
            weights: try weights(instants, parts, health, from: store),
            goals: GoalBook(
                revisions: try store.fetch(GoalRevision.self).map(\.value).filter { parts.include($0.metric) },
                overrides: try store.fetch(GoalOverride.self).map(\.value).filter { parts.include($0.metric) }
            )
        )
        if parts.contains(.health) {
            input.activity = health?.days ?? []
            input.workouts = health?.workouts ?? []
            input.expenditure = preferences.expenditure
            input.profile = preferences.profile
        }
        if parts.contains(.doses) {
            let doses = try DoseLedger.load(range, calendar: calendar, from: store)
            let products = try store.fetch(MedicationProduct.self).map(\.value)
            input.adherence = AdherenceReport(ledger: doses, range: range, cutoff: now, calendar: calendar).daily
            input.supplements = SupplementIntake(range: range, calendar: calendar, ledger: doses, products: products, now: now).days
        }
        return engine.report(scope, containing: day, from: input)
    }

    /// Weight has its own switch, wherever a reading came from.
    private static func weights(
        _ query: RecordQuery, _ parts: Set<ExportPart>, _ health: HealthSnapshot?, from store: StoreEngine
    ) throws -> [WeightEntry] {
        guard parts.contains(.weight) else { return [] }
        return try store.fetch(WeightEntry.self, query).map(\.value) + (health?.weightEntries ?? [])
    }
}

extension Set<ExportPart> {
    /// A goal for one product names it, so it follows the switch for medicines.
    fileprivate func include(_ metric: GoalMetric) -> Bool {
        switch metric {
        case .adherence: contains(.doses)
        case .weight: contains(.weight)
        default: true
        }
    }
}
