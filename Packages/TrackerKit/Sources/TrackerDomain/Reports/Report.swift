import Foundation

/// Where a nutrient amount comes from.
public struct NutrientSources: Sendable, Hashable {
    public let food: NutrientTotal
    public let supplements: NutrientTotal
    /// Plans in the period. Shown below the line and part of no total.
    public let planned: NutrientTotal
}

/// Everything about one metric in one period.
public struct MetricReport: Sendable, Hashable, Identifiable {
    public let metric: ReportMetric
    /// Days that have started, today included.
    public let figure: MetricFigure
    /// One point per day of the whole period, with the daily target in force.
    public let series: [DayPoint]
    /// The same metric over `Report.priorRange`. Its own day counts disclose how comparable it is.
    public let prior: MetricFigure?
    /// Difference from the prior period on the one basis that compares fairly: complete-day means for daily
    /// amounts, totals at the same number of days for training, the trend for weight and the ratio for adherence.
    /// `nil` without both sides.
    public let change: Rational?
    public let target: TargetReport?
    /// Set for nutrients only.
    public let sources: NutrientSources?
    /// Hours of burn that `figure` and `prior` lack, for burn and balance only. The real burn is higher then, and the real
    /// balance lower.
    public let gap: TimeInterval
    public let priorGap: TimeInterval

    public var id: ReportMetric { metric }
}

/// Modelled expenditure over the days that have started. It is not one of `Report.metrics`, so nothing can mix
/// it with Health values by accident.
public struct ModeledSeries: Sendable, Hashable {
    public let points: [DayPoint]
    public let total: Rational?
    /// Why there is no estimate. Empty when every day has one.
    public let reasons: Set<ModeledExpenditure.Reason>

    /// Days behind `total`. The others have no estimate.
    public var days: Int { points.count { $0.value != nil } }
    public var dayMean: Rational? { total.map { $0 / Rational(days) } }
}

/// Weight over a period. Never a sum.
public struct WeightReport: Sendable, Hashable {
    /// One comparable value per measured day of the period.
    public let observations: [DailyWeight]
    /// Trailing seven-day mean for each day that has started, with its count.
    public let trend: [WeightWindow]
    /// Trailing mean just before the period.
    public let start: WeightWindow
    /// Trailing mean on the last day that has started.
    public let end: WeightWindow
    /// Start to end. `nil` unless both qualify and share no day.
    public let change: WeightChange?
    /// The last seven days against the seven before them.
    public let recentChange: WeightChange?
    /// Every measured day of the period, and those before it that `end` reaches back to.
    let measuredDays: [DailyWeight]
}

/// Immutable result for one day, week, month or run of seven days. Every screen and export reads this.
public struct Report: Sendable, Equatable {
    public struct Day: Sendable, Equatable, Identifiable {
        public enum Status: String, Sendable, Hashable, Codable, CaseIterable {
            /// Marked complete by the person, and every item has known energy.
            case complete
            /// Something is logged, but the day is not confirmed complete or an item is unresolved.
            case partial
            /// A gap: nothing was logged and nothing was said about the day.
            case unlogged
            /// Today with nothing logged yet. Not a gap.
            case open
            case upcoming
        }

        public let date: LocalDate
        public let status: Status
        /// Meals eaten, planned and skipped, with their totals.
        public let intake: DayIntake
        public let supplements: [NutrientID: NutrientTotal]
        /// Outcomes of due doses per product.
        public let doses: [UUID: AdherenceCounts]

        public var id: LocalDate { date }
    }

    /// One thing behind a number, so the original can be opened and corrected.
    public struct Contribution: Sendable, Hashable, Identifiable {
        public enum Source: Sendable, Hashable {
            /// A meal or a weight entry in the diary.
            case record(RecordKey)
            case supplements(LocalDate)
            /// Imported Health totals of one day. They can be refreshed, not edited.
            case healthDay(LocalDate)
            case workout(UUID)
            case doses(product: UUID, date: LocalDate)
            /// A whole day with its own report, for figures that combine intake and burn.
            case day(LocalDate)
        }

        public let source: Source
        public let date: LocalDate
        /// `nil` when the entry does not state this metric.
        public let value: Rational?
        /// Partial when the entry knows only some of it.
        public let coverage: MetricCoverage

        /// A workout across midnight appears on both days, so the source alone is not unique.
        public struct ID: Sendable, Hashable {
            let source: Source
            let date: LocalDate
        }

        public var id: ID { ID(source: source, date: date) }
    }

    public let scope: ReportScope
    public let range: DayRange
    /// Days that have started, today included. Empty for a period in the future.
    public let elapsed: DayRange
    /// False while today is still inside the period.
    public let isOver: Bool
    /// As many days as have elapsed, one period earlier, clipped to the length of that period.
    public let priorRange: DayRange?
    /// Every day of the period, upcoming ones included.
    public let days: [Day]
    /// Health energy and balance for the days that have started.
    public let energy: EnergyStatement
    public let modeled: ModeledSeries
    public let weight: WeightReport
    /// Workouts that touch the days that have started.
    public let workouts: [HealthWorkout]
    /// Nutrients first, then activity, weight and adherence. The four label values are always present.
    public let metrics: [MetricReport]
    let training: [TrainingDay]

    public subscript(_ metric: ReportMetric) -> MetricReport? { metrics.first { $0.metric == metric } }

    /// Days with a given intake status. `.unlogged` lists the gaps.
    public func days(_ status: Day.Status) -> [LocalDate] { days.filter { $0.status == status }.map(\.date) }

    // MARK: Drill-down

    /// Entries behind `figure.actual`, oldest first. For daily amounts their values add up to it. For weight they are
    /// all measured days, because the mean of the last seven is only the end of the line.
    public func contributors(to metric: ReportMetric) -> [Contribution] {
        switch metric {
        case .nutrient(let id):
            days.filter { elapsed.contains($0.date) }.flatMap { $0.contributions(to: id) }
        case .activeEnergy: contributions(energy.days.map(\.activePoint), Contribution.Source.healthDay)
        case .restingEnergy: contributions(energy.days.map(\.restingPoint), Contribution.Source.healthDay)
        case .totalBurn: contributions(energy.days.map(\.burnPoint), Contribution.Source.healthDay)
        case .balance: contributions(energy.days.map(\.balancePoint), Contribution.Source.day)
        case .steps, .exerciseMinutes: contributions(self[metric]?.series ?? [], Contribution.Source.healthDay)
        case .trainingSessions, .trainingMinutes:
            training.flatMap { day in
                day.parts.compactMap { part in
                    if metric == .trainingSessions && !part.startsHere { return nil }
                    return Contribution(
                        source: .workout(part.workoutID), date: day.date,
                        value: metric == .trainingSessions ? 1 : part.minutes, coverage: .usable
                    )
                }
            }
        case .weight:
            weight.measuredDays.map {
                Contribution(source: .record(RecordKey(.weight, $0.entryID)), date: $0.date, value: $0.kilograms,
                             coverage: .usable)
            }
        case .adherence(let product):
            days.filter { elapsed.contains($0.date) }.flatMap { day in
                day.doses.filter { (product == nil || $0.key == product) && $0.value.eligible > 0 }
                    .sorted { $0.key.uuidString < $1.key.uuidString }
                    .map { id, counts in
                        Contribution(source: .doses(product: id, date: day.date), date: day.date, value: counts.ratio,
                                     coverage: counts.coverage)
                    }
            }
        }
    }

    private func contributions(
        _ points: [DayPoint], _ source: (LocalDate) -> Contribution.Source
    ) -> [Contribution] {
        points.compactMap { point in
            point.value.map {
                Contribution(source: source(point.date), date: point.date, value: $0, coverage: point.coverage)
            }
        }
    }
}

extension Report.Day {
    /// Meals in the order they were eaten, then supplements. Entries that do not state the nutrient stay in the
    /// list, because they are the reason a total is incomplete.
    func contributions(to nutrient: NutrientID) -> [Report.Contribution] {
        var result = intake.consumed.map { meal in
            let total = meal.totals[nutrient]
            return Report.Contribution(
                source: .record(meal.key), date: date, value: total.knownValue, coverage: total.metricCoverage
            )
        }
        if let taken = supplements[nutrient], let value = taken.knownValue {
            result.append(Report.Contribution(
                source: .supplements(date), date: date, value: value, coverage: taken.metricCoverage
            ))
        }
        return result
    }
}

/// Workout parts that fall on one day.
struct TrainingDay: Sendable, Equatable {
    struct Part: Sendable, Equatable {
        let workoutID: UUID
        /// A session counts once, on the day it began.
        let startsHere: Bool
        let minutes: Rational
    }

    let date: LocalDate
    var parts: [Part] = []
}

extension NutrientTotal {
    var metricCoverage: MetricCoverage {
        switch coverage {
        case .none: .unavailable
        case .partial: .partial
        case .complete: .usable
        }
    }
}

extension AdherenceCounts {
    /// An unlogged dose is unknown, so a ratio with any of them is only a lower bound.
    var coverage: MetricCoverage { eligible == 0 ? .unavailable : unlogged == 0 ? .usable : .partial }
}
