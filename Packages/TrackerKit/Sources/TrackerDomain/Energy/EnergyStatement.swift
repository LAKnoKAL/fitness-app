import Foundation

/// Why a day has no burn or no balance. Several can apply at once.
public enum EnergyIssue: String, Sendable, Hashable, Codable, CaseIterable {
    /// Nothing readable. Health does not say whether access was refused or nothing was recorded.
    case noHealthData
    case restingMissing
    case activeMissing
    /// Resting energy does not span the day.
    case restingGaps
    /// The person shares only recent history and it does not contain the whole day.
    case historyLimited
    case dayRunning
    /// The day is over, but Health was last read before it ended.
    case needsRefresh
    /// The person has not marked the day complete.
    case intakeIncomplete
    /// Something eaten has no known amount or no known energy.
    case unresolvedFood
}

/// Intake against burn for one day. Burn is resting plus active energy from Health, once.
/// Workouts, steps and exercise minutes are already inside active energy, and none of this changes the food budget.
public struct DayEnergy: Sendable, Hashable, Identifiable {
    public let date: LocalDate
    public let active: MetricReading
    public let resting: MetricReading
    public let refreshedAt: Date?
    /// Confirmed food plus calories that supplements declare. `nil` when nothing is known.
    public let intake: Rational?
    /// Whole-day burn, or `nil` with the reasons in `issues`.
    public let burn: Rational?
    /// Intake minus burn for a complete day. Negative is an estimated deficit.
    public let balance: Rational?
    /// Recorded part of an unfinished or patchy day. Always show it as partial.
    public let burnSoFar: Rational?
    /// Intake minus burn up to `recordedUntil`, while the day runs without gaps. Always show it as partial.
    public let balanceSoFar: Rational?
    /// How far the burn reaches: to the end of the day, or to the last sample of energy while the day runs. Samples arrive
    /// late, so that can be well before `refreshedAt`.
    public let recordedUntil: Date?
    /// Hours that `burn` or `burnSoFar` lacks, see `ActivityDay.gap`. The real balance is lower then.
    public let gap: TimeInterval?
    /// Something was eaten or logged after `recordedUntil`, so eaten and burned so far may not cover the same hours.
    public let ateSince: Bool
    /// Empty exactly when the day has a balance. In the order of `EnergyIssue`.
    public let issues: [EnergyIssue]

    public var id: LocalDate { date }

    /// A supplement without declared calories is not food nobody resolved, so it never blocks the day.
    public init(
        intake day: DayIntake, supplementEnergy: NutrientTotal = .empty, activity: ActivityDay?, now: Date,
        calendar: ReportingCalendar
    ) {
        let isOver = day.date < calendar.localDate(of: now)
        let limits = activity?.limits ?? []
        let isHistoryLimited = activity?.historyLimited.isDisjoint(with: [.activeEnergy, .restingEnergy]) == false
        let active = activity?[.activeEnergy] ?? .unavailable
        let resting = activity?[.restingEnergy] ?? .unavailable
        let hasUnresolvedFood = !day.consumed.isEmpty && day.totals[.energy].coverage != .complete
        let known = [day.energy, supplementEnergy.knownValue].compactMap { $0 }
        let intake = known.isEmpty ? nil : known.sum()
        let burn = isOver ? EnergyMath.burn(resting: resting, active: active) : nil

        var issues: Set<EnergyIssue> = []
        switch (active.value, resting.value) {
        case (nil, nil): issues.insert(.noHealthData)
        case (_, nil): issues.insert(.restingMissing)
        case (nil, _): issues.insert(.activeMissing)
        default: break
        }
        if limits.contains(.restingGaps) { issues.insert(.restingGaps) }
        if isHistoryLimited { issues.insert(.historyLimited) }
        if !isOver {
            issues.insert(.dayRunning)
        } else if limits.contains(.readBeforeDayEnded) {
            issues.insert(.needsRefresh)
        }
        if !day.isMarkedComplete { issues.insert(.intakeIncomplete) }
        if hasUnresolvedFood { issues.insert(.unresolvedFood) }

        date = day.date
        self.active = active
        self.resting = resting
        refreshedAt = activity?.refreshedAt
        self.intake = intake
        self.burn = burn
        balance = day.isComplete ? EnergyMath.balance(intake: intake, burn: burn) : nil
        self.issues = EnergyIssue.allCases.filter(issues.contains)

        let recordedUntil = activity?.recordedUntil
        // When a supplement was taken is not known here, and its few calories decide nothing.
        let ateSince = !isOver && day.consumed.contains { meal in recordedUntil.map { meal.latestInstant > $0 } ?? false }
        self.recordedUntil = recordedUntil
        self.ateSince = ateSince
        guard let activePart = active.value, let restingPart = resting.value else {
            burnSoFar = nil
            balanceSoFar = nil
            gap = nil
            return
        }
        gap = activity?.gap
        burnSoFar = burn == nil ? restingPart + activePart : nil
        let coversTheSameHours = !isOver && !isHistoryLimited && limits == [.readBeforeDayEnded] && !ateSince
        // A capsule with a few calories on its label is no record of what was eaten.
        balanceSoFar = coversTheSameHours && !hasUnresolvedFood && day.energy != nil
            ? EnergyMath.balance(intake: intake, burn: burnSoFar) : nil
    }
}

extension MealEntry {
    /// A meal names no hour and is stored at a usual one. Then nobody knows more than that it was eaten before it was
    /// logged.
    fileprivate var latestInstant: Date { timePrecision == .exact ? instant : max(instant, confirmedAt ?? instant) }
}

/// Energy for a run of days. Every figure carries its own day count, because they rarely cover the same days.
public struct EnergyStatement: Sendable, Hashable {
    public let days: [DayEnergy]
    /// Everything recorded, partial days included. Adding `active` and `resting` does not give `burn`.
    public let active: MetricFigure
    public let resting: MetricFigure
    /// Days on which both parts are usable.
    public let burn: MetricFigure
    /// Hours that `burn` lacks on the days it counts, zero when nothing worth mentioning is missing.
    public let gap: TimeInterval
    /// Complete intake days with usable burn, matched day by day. Never the difference of two totals.
    public let balance: MetricFigure
    /// Hours that the burn lacks on the days that have a balance. The real balance is lower then.
    public let balanceGap: TimeInterval
    /// Number of days each reason applies to.
    public let issues: [EnergyIssue: Int]

    public init(days: [DayEnergy]) {
        self.days = days
        active = MetricFigure(adding: days.map(\.activePoint))
        resting = MetricFigure(adding: days.map(\.restingPoint))
        burn = MetricFigure(adding: days.map(\.burnPoint))
        gap = days.filter { $0.burn != nil }.compactMap(\.gap).reduce(0, +)
        balance = MetricFigure(adding: days.map(\.balancePoint))
        balanceGap = days.filter { $0.balance != nil }.compactMap(\.gap).reduce(0, +)
        issues = days.flatMap(\.issues).reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }
}

extension DayEnergy {
    var activePoint: DayPoint { DayPoint(date: date, value: active.value, coverage: active.coverage) }
    var restingPoint: DayPoint { DayPoint(date: date, value: resting.value, coverage: resting.coverage) }
    var burnPoint: DayPoint { DayPoint(date: date, value: burn, coverage: .usable) }
    var balancePoint: DayPoint { DayPoint(date: date, value: balance, coverage: .usable) }
}
