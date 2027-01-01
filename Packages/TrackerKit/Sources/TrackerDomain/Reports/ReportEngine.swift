import Foundation

/// Records a report is built from. Extra records outside the period do no harm.
public struct ReportInput: Sendable {
    public var meals: [MealEntry]
    public var reviews: [DayReview]
    public var activity: [ActivityDay]
    /// Pass every workout the app knows, not only this period's. One readable workout is the evidence that
    /// a week without any is a real zero and not a missing permission.
    public var workouts: [HealthWorkout]
    public var weights: [WeightEntry]
    public var goals: GoalBook
    /// Outcomes of doses that were due, per product and scheduled day.
    public var adherence: [UUID: [LocalDate: AdherenceCounts]]
    /// Nutrients from supplements, by the day they were actually taken.
    public var supplements: [LocalDate: [NutrientID: NutrientTotal]]
    public var expenditure: ExpenditureModel
    /// Used for the modelled series only.
    public var profile: BodyProfile

    public init(
        meals: [MealEntry] = [], reviews: [DayReview] = [], activity: [ActivityDay] = [],
        workouts: [HealthWorkout] = [], weights: [WeightEntry] = [],
        goals: GoalBook = GoalBook(revisions: [], overrides: []),
        adherence: [UUID: [LocalDate: AdherenceCounts]] = [:],
        supplements: [LocalDate: [NutrientID: NutrientTotal]] = [:], expenditure: ExpenditureModel = .none,
        profile: BodyProfile = BodyProfile()
    ) {
        self.meals = meals
        self.reviews = reviews
        self.activity = activity
        self.workouts = workouts
        self.weights = weights
        self.goals = goals
        self.adherence = adherence
        self.supplements = supplements
        self.expenditure = expenditure
        self.profile = profile
    }
}

/// Builds every report the same way. A day, a week and a month differ only in the days they cover.
public struct ReportEngine: Sendable {
    public let calendar: ReportingCalendar
    public let clock: any TimeSource

    public init(calendar: ReportingCalendar, clock: any TimeSource) {
        self.calendar = calendar
        self.clock = clock
    }

    public func range(_ scope: ReportScope, containing day: LocalDate) -> DayRange {
        guard let period = scope.period else {
            return DayRange(start: day.adding(days: -6), end: day.adding(days: 1))
        }
        return calendar.range(period, containing: day)
    }

    /// Days whose records `report` looks at: the period, the one before it, and the two weeks of weights and
    /// the evening workouts that reach into them.
    public func requiredRange(_ scope: ReportScope, containing day: LocalDate) -> DayRange {
        let range = range(scope, containing: day)
        return DayRange(start: previous(scope, before: range).start.adding(days: -14), end: range.end)
    }

    public func report(_ scope: ReportScope, containing day: LocalDate, from input: ReportInput) -> Report {
        let now = clock.now
        let today = calendar.localDate(of: now)
        let range = range(scope, containing: day)
        let elapsed = DayRange(start: range.start, end: max(range.start, min(range.end, today.adding(days: 1))))
        let prior = elapsed.isEmpty ? nil : previous(scope, before: range).prefix(elapsed.count)
        let facts = ReportFacts(
            range: DayRange(start: prior?.start ?? range.start, end: range.end), today: today, input: input,
            calendar: calendar, now: now
        )
        let elapsedInterval = calendar.interval(of: elapsed)
        return Report(
            scope: scope, range: range, elapsed: elapsed, isOver: range.end <= today, priorRange: prior,
            days: facts.days(in: range), energy: facts.energy(over: elapsed), modeled: facts.modeled(over: elapsed),
            weight: facts.weight(over: elapsed, startingAt: range.start),
            workouts: input.workouts.filter { $0.touches(elapsedInterval) }
                .sorted { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) },
            metrics: facts.metrics(in: range).map {
                metricReport($0, scope: scope, range: range, elapsed: elapsed, prior: prior, facts: facts)
            },
            training: elapsed.days.compactMap { facts.training[$0] }
        )
    }

    private func previous(_ scope: ReportScope, before range: DayRange) -> DayRange {
        self.range(scope, containing: range.start.adding(days: -1))
    }

    // MARK: One metric

    private func metricReport(
        _ metric: ReportMetric, scope: ReportScope, range: DayRange, elapsed: DayRange, prior: DayRange?,
        facts: ReportFacts
    ) -> MetricReport {
        let goals = facts.input.goals
        let series = range.days.map { day in
            facts.point(metric, on: day, target: metric.goalMetric.flatMap { goals.dailyTarget($0, on: day) })
        }
        let figure = facts.figure(metric, over: elapsed)
        let priorFigure = prior.map { facts.figure(metric, over: $0) }
        return MetricReport(
            metric: metric, figure: figure, series: series, prior: priorFigure,
            change: change(metric, figure, priorFigure, elapsed: elapsed, prior: prior, today: facts.today),
            target: target(
                metric, scope: scope, range: range, elapsed: elapsed, series: series, figure: figure, facts: facts
            ),
            sources: facts.sources(of: metric, in: range, elapsed: elapsed),
            gap: facts.gap(metric, over: elapsed), priorGap: prior.map { facts.gap(metric, over: $0) } ?? 0
        )
    }

    private func change(
        _ metric: ReportMetric, _ figure: MetricFigure, _ prior: MetricFigure?, elapsed: DayRange,
        prior priorRange: DayRange?, today: LocalDate
    ) -> Rational? {
        guard let prior, let priorRange else { return nil }
        let sides: (now: Rational?, before: Rational?)
        switch metric {
        case .weight:
            // Trailing windows that share days would compare a week with itself.
            guard priorRange.last.days(until: elapsed.last) >= WeightTrend.windowDays else { return nil }
            sides = (figure.actual, prior.actual)
        case .trainingSessions, .trainingMinutes:
            // A day nobody read can hide a workout. Only today is never whole before it is over.
            let running = elapsed.contains(today) ? 1 : 0
            guard figure.days - figure.completeDays <= running, prior.completeDays == prior.days else { return nil }
            // A longer month has room for more workouts, so the earlier one counts at its own pace.
            sides = (figure.actual, prior.actual.map { $0 * Rational(figure.days, prior.days) })
        case .adherence:
            sides = (figure.actual, prior.actual)
        default:
            sides = (figure.completeDayMean, prior.completeDayMean)
        }
        guard let now = sides.now, let before = sides.before else { return nil }
        return now - before
    }

    // MARK: Goals

    private func target(
        _ metric: ReportMetric, scope: ReportScope, range: DayRange, elapsed: DayRange, series: [DayPoint],
        figure: MetricFigure, facts: ReportFacts
    ) -> TargetReport? {
        guard let goal = metric.goalMetric else { return nil }
        let goals = facts.input.goals
        let isOver = range.end <= facts.today
        let explicit = scope.period.flatMap { period -> GoalTarget? in
            guard period != .day else { return nil }
            return goals.override(for: goal, period: period, start: range.start)?.target
                ?? goals.revision(for: goal, period: period, on: range.start)?.target
        }
        guard goal.isAdditive else {
            // Weight and ratios have one value per period, so the target in force on its last known day applies.
            let lastDay = elapsed.isEmpty ? range.last : elapsed.last
            guard let target = explicit ?? goals.dailyTarget(goal, on: lastDay) else { return nil }
            let comparison = TargetComparison(target: target, days: range.count, actual: figure.actual)
            return TargetReport(
                rolled: nil, rolledDays: 0, dayStatuses: [:], explicit: explicit, full: comparison, elapsed: nil, completeDays: nil,
                remaining: nil, status: endpointStatus(metric, target, figure: figure, isOver: isOver)
            )
        }

        let targeted = series.filter { $0.target != nil }
        let rolled = GoalTarget.total(of: targeted.compactMap(\.target))
        guard let fullTarget = explicit ?? rolled else { return nil }
        // Only days the target covers are compared with it.
        let covered = explicit == nil ? targeted : series
        let started = covered.filter { elapsed.contains($0.date) }
        let total = MetricFigure(adding: started)
        let full = TargetComparison(target: fullTarget, days: covered.count, actual: total.actual)
        var elapsedComparison: TargetComparison? = isOver ? full : nil
        if !isOver { elapsedComparison = compare(targeted.filter { elapsed.contains($0.date) }) }

        let isReference = goal == .totalBurnReference
        // Nothing more can be recorded once every day has passed and is whole.
        let isFinal = started.count == covered.count && total.coverage == .usable
        let bound = facts.lessThanBound(metric, on: started.map(\.date))
        var status = isOver ? GoalStatus.unknown : .undecided
        if let actual = total.actual {
            status = fullTarget.status(low: actual, high: isFinal ? actual + bound : nil, for: metric, isOver: isOver)
        }
        return TargetReport(
            rolled: rolled, rolledDays: targeted.count,
            dayStatuses: isReference ? [:] : statuses(of: targeted.filter { elapsed.contains($0.date) }, metric, facts: facts),
            explicit: explicit, full: full, elapsed: elapsedComparison,
            completeDays: compare(targeted.filter { $0.coverage == .usable }),
            remaining: isReference ? nil : remaining(fullTarget, actual: total.actual, isOver: isOver),
            status: isReference ? nil : status
        )
    }

    /// Each day against its own target. A day with gaps is neither met nor missed.
    private func statuses(of days: [DayPoint], _ metric: ReportMetric, facts: ReportFacts) -> [GoalStatus: Int] {
        days.reduce(into: [:]) { counts, day in
            guard let target = day.target else { return }
            let isOver = day.date < facts.today
            var status = isOver ? GoalStatus.unknown : .undecided
            if let value = day.value {
                let high = day.coverage == .usable ? value + facts.lessThanBound(metric, on: [day.date]) : nil
                status = target.status(low: value, high: high, for: metric, isOver: isOver)
            }
            counts[status, default: 0] += 1
        }
    }

    /// Values and targets of exactly the same days.
    private func compare(_ points: [DayPoint]) -> TargetComparison? {
        GoalTarget.total(of: points.compactMap(\.target)).map {
            TargetComparison(target: $0, days: points.count, actual: MetricFigure(adding: points).actual)
        }
    }

    private func remaining(_ target: GoalTarget, actual: Rational?, isOver: Bool) -> Rational? {
        if let actual { return EnergyMath.remaining(target: target.ceiling, intake: actual) }
        return isOver ? nil : target.ceiling
    }

    private func endpointStatus(
        _ metric: ReportMetric, _ target: GoalTarget, figure: MetricFigure, isOver: Bool
    ) -> GoalStatus {
        guard let actual = figure.actual else { return isOver ? .unknown : .undecided }
        guard let doses = figure.doses else {
            return target.status(low: actual, high: actual, for: metric, isOver: isOver)
        }
        // More doses may still come due, and an unlogged one may have been taken.
        let low: Rational = isOver ? actual : 0
        let high = isOver ? Rational(doses.taken + doses.unlogged, doses.eligible) : 1
        return target.status(low: low, high: high, for: metric, isOver: isOver)
    }
}
