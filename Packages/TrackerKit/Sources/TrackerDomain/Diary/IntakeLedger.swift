import Foundation

/// Everything about food for one calendar day in the reporting zone.
public struct DayIntake: Sendable, Equatable, Identifiable {
    public let date: LocalDate
    public let consumed: [MealEntry]
    /// Shown below the line. Never part of `totals`.
    public let planned: [MealEntry]
    public let skipped: [MealEntry]
    /// Food only.
    public let totals: NutrientTotals
    /// Food together with what the labels of supplements taken this day declare. This is what goals are held against.
    public let eaten: NutrientTotals
    public let plannedTotals: NutrientTotals
    /// The person marked the day complete.
    public let isMarkedComplete: Bool

    public var id: LocalDate { date }

    /// Confirmed kcal so far. `nil` means nothing was logged, which is not the same as zero.
    /// A day explicitly marked complete with no food is a real zero.
    public var energy: Rational? {
        if consumed.isEmpty { return isMarkedComplete ? 0 : nil }
        return totals[.energy].knownValue
    }

    /// `energy` with the calories of supplements. The number behind "eaten" on every screen.
    public var eatenEnergy: Rational? {
        let declared = eaten[.energy].known - totals[.energy].known
        guard let energy else { return declared.isPositive ? declared : nil }
        return energy + declared
    }

    /// Usable for averages and balance: confirmed complete, and every entry has known energy.
    public var isComplete: Bool {
        isMarkedComplete && (consumed.isEmpty || totals[.energy].coverage == .complete)
    }

    public var unresolvedComponents: [MealComponent] {
        consumed.flatMap(\.components).filter { $0.portion.resolved == nil || $0.food.nutrients[.energy] == nil }
    }

    /// Nothing logged, nothing marked. Different from a skipped meal.
    public var isUnlogged: Bool { consumed.isEmpty && skipped.isEmpty && !isMarkedComplete }
}

/// Groups meals by reporting day. The only place where intake is added up.
public struct IntakeLedger: Sendable, Equatable {
    public let range: DayRange
    public let days: [DayIntake]

    /// - Parameter supplements: Nutrients from supplements per day, see `SupplementIntake.days`.
    public init(
        range: DayRange, calendar: ReportingCalendar, meals: [MealEntry], reviews: [DayReview],
        supplements: [LocalDate: [NutrientID: NutrientTotal]] = [:]
    ) {
        self.range = range
        var byDay: [LocalDate: [MealEntry]] = [:]
        for meal in meals {
            let day = calendar.localDate(of: meal.instant)
            if range.contains(day) { byDay[day, default: []].append(meal) }
        }
        let completed = Set(reviews.filter(\.intakeComplete).map(\.date))
        days = range.days.map { day in
            let entries = (byDay[day] ?? []).sorted {
                ($0.instant, $0.id.uuidString) < ($1.instant, $1.id.uuidString)
            }
            let consumed = entries.filter { $0.state == .consumed }
            let planned = entries.filter { $0.state == .planned }
            let totals = Self.totals(consumed)
            var eaten = totals
            eaten.addDeclared(supplements[day] ?? [:])
            return DayIntake(
                date: day, consumed: consumed, planned: planned, skipped: entries.filter { $0.state == .skipped },
                totals: totals, eaten: eaten, plannedTotals: Self.totals(planned),
                isMarkedComplete: completed.contains(day)
            )
        }
    }

    public static func totals(_ meals: [MealEntry]) -> NutrientTotals {
        var totals = NutrientTotals()
        for meal in meals { totals.merge(meal.totals) }
        return totals
    }

    public subscript(_ date: LocalDate) -> DayIntake? {
        range.contains(date) ? days[range.start.days(until: date)] : nil
    }

    public var totals: NutrientTotals {
        var totals = NutrientTotals()
        for day in days { totals.merge(day.totals) }
        return totals
    }

    /// Food and declared supplements over the range.
    public var eaten: NutrientTotals {
        var totals = NutrientTotals()
        for day in days { totals.merge(day.eaten) }
        return totals
    }

    /// Confirmed kcal over the range, supplements included, or `nil` when no day has any.
    public var eatenEnergy: Rational? {
        let known = days.compactMap(\.eatenEnergy)
        return known.isEmpty ? nil : known.sum()
    }

    /// Confirmed kcal over the range, or `nil` when no day has any.
    public var energy: Rational? {
        let known = days.compactMap(\.energy)
        return known.isEmpty ? nil : known.sum()
    }

    public var completeDays: [DayIntake] { days.filter(\.isComplete) }

    /// Mean over complete days only. Missing days are left out, never counted as zero.
    public var completeDayMean: Rational? {
        let values = completeDays.compactMap(\.energy)
        return values.isEmpty ? nil : values.sum() / Rational(values.count)
    }
}

extension IntakeLedger {
    /// The days as every screen shows them: food, reviews and what supplements declare.
    public static func load(
        _ range: DayRange, calendar: ReportingCalendar, now: Date, from reader: RecordReading
    ) throws -> IntakeLedger {
        IntakeLedger(
            range: range, calendar: calendar,
            meals: try reader.fetch(MealEntry.self, RecordQuery(instants: calendar.interval(of: range))).map(\.value),
            reviews: try reader.fetch(DayReview.self, RecordQuery(days: range)).map(\.value),
            supplements: try SupplementIntake.load(range, calendar: calendar, now: now, from: reader).days
        )
    }
}
