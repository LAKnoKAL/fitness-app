/// One metric on one day, ready for a chart. A day without data has no value and is never drawn as zero.
public struct DayPoint: Sendable, Hashable, Identifiable {
    public let date: LocalDate
    public let value: Rational?
    public let coverage: MetricCoverage
    /// Daily target in force on that day, so a chart shows a goal change where it happened.
    public let target: GoalTarget?
    /// False for calories of a supplement on a day without any food record. They count in totals, and in no mean.
    public let describesDay: Bool

    public var id: LocalDate { date }

    public init(
        date: LocalDate, value: Rational?, coverage: MetricCoverage, target: GoalTarget? = nil, describesDay: Bool = true
    ) {
        self.date = date
        self.value = value
        self.coverage = value == nil ? .unavailable : coverage
        self.target = target
        self.describesDay = describesDay
    }
}

/// One metric over a run of days, always with the number of days behind it.
public struct MetricFigure: Sendable, Hashable {
    /// Sum for daily amounts, end-of-period trend for weight, ratio for adherence. `nil` means unknown.
    public let actual: Rational?
    /// Usable only when every day is whole.
    public let coverage: MetricCoverage
    public let days: Int
    /// Days with any known value, partial ones included. See `DayPoint.describesDay` for the exception.
    public let observedDays: Int
    /// Days whose value is known to be whole.
    public let completeDays: Int
    /// Mean over complete days. The only mean that may be compared between periods.
    public let completeDayMean: Rational?
    /// Known amount per observed day. A lower bound when some days are partial, which is normal for vitamins
    /// because few foods state them.
    public let observedDayMean: Rational?
    /// Outcome counts behind an adherence ratio.
    public let doses: AdherenceCounts?

    /// Weight: the value at the end of the period. It has no daily mean on purpose, the trend is the mean.
    init(endpoint: Rational?, days: Int, observedDays: Int) {
        actual = endpoint
        coverage = endpoint == nil ? .unavailable : .usable
        self.days = days
        self.observedDays = observedDays
        completeDays = observedDays
        completeDayMean = nil
        observedDayMean = nil
        doses = nil
    }

    /// Adherence: counts are added first and divided once. Percentages are never averaged.
    init(adding counts: [AdherenceCounts]) {
        let total = counts.reduce(AdherenceCounts(), +)
        let due = counts.filter { $0.eligible > 0 }
        actual = total.ratio
        coverage = total.coverage
        days = counts.count
        observedDays = due.count
        completeDays = due.filter { $0.unlogged == 0 }.count
        completeDayMean = nil
        observedDayMean = nil
        doses = total
    }

    /// Adds up daily amounts. This is the only place where days are combined, so a period always equals the
    /// sum of its parts, however it is split.
    init(adding points: [DayPoint]) {
        let known = points.compactMap(\.value)
        let observed = points.filter(\.describesDay).compactMap(\.value)
        let whole = points.filter { $0.coverage == .usable }.compactMap(\.value)
        actual = known.isEmpty ? nil : known.sum()
        days = points.count
        observedDays = observed.count
        completeDays = whole.count
        coverage = known.isEmpty ? .unavailable : whole.count == points.count ? .usable : .partial
        completeDayMean = whole.isEmpty ? nil : whole.sum() / Rational(whole.count)
        observedDayMean = observed.isEmpty ? nil : observed.sum() / Rational(observed.count)
        doses = nil
    }
}
