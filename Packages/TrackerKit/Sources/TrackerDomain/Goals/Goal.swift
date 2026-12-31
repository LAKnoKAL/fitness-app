import Foundation

/// What a goal measures. Stored as a readable string so exports stay understandable.
public enum GoalMetric: Sendable, Hashable, Codable, CustomStringConvertible {
    /// Eaten amount. `.nutrient(.energy)` is the calorie target.
    case nutrient(NutrientID)
    case activeEnergy, steps, trainingSessions, trainingMinutes
    /// Planning reference only. Never treated as measured burn.
    case totalBurnReference
    case weight
    /// Share of scheduled doses recorded as taken, for one product or for all of them.
    case adherence(UUID?)

    public static let energyIntake = GoalMetric.nutrient(.energy)

    /// Daily targets of additive metrics can be summed into a week or month. Weight and ratios cannot.
    public var isAdditive: Bool {
        switch self {
        case .weight, .adherence: false
        default: true
        }
    }

    /// What people usually mean by a number for this metric. The form starts with it, and nothing else depends on it.
    public var usualStyle: GoalTarget.Style {
        switch self {
        case .nutrient(let id):
            [.protein, .fiber].contains(id) || [.vitamin, .mineral, .fattyAcid].contains(id.definition.group) ? .atLeast : .atMost
        case .activeEnergy, .steps, .trainingSessions, .trainingMinutes, .adherence: .atLeast
        case .totalBurnReference, .weight: .about
        }
    }

    public var description: String {
        switch self {
        case .nutrient(let id): "nutrient:" + id.rawValue
        case .activeEnergy: "active_energy"
        case .steps: "steps"
        case .trainingSessions: "training_sessions"
        case .trainingMinutes: "training_minutes"
        case .totalBurnReference: "total_burn_reference"
        case .weight: "weight"
        case .adherence(let product): "adherence" + (product.map { ":" + $0.uuidString } ?? "")
        }
    }

    public init?(_ text: String) {
        if text.hasPrefix("nutrient:") {
            self = .nutrient(NutrientID(rawValue: String(text.dropFirst("nutrient:".count))))
            return
        }
        if text.hasPrefix("adherence:") {
            guard let id = UUID(uuidString: String(text.dropFirst("adherence:".count))) else { return nil }
            self = .adherence(id)
            return
        }
        switch text {
        case "active_energy": self = .activeEnergy
        case "steps": self = .steps
        case "training_sessions": self = .trainingSessions
        case "training_minutes": self = .trainingMinutes
        case "total_burn_reference": self = .totalBurnReference
        case "weight": self = .weight
        case "adherence": self = .adherence(nil)
        default: return nil
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let value = GoalMetric(text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown metric \(text)")
        }
        self = value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

public struct GoalTarget: Sendable, Hashable, Codable {
    public enum Style: String, Sendable, Hashable, Codable, CaseIterable { case atMost, atLeast, about, range }

    public var style: Style
    public var value: Rational
    /// Upper end, for `.range` only.
    public var upper: Rational?

    public init(_ style: Style, _ value: Rational, upper: Rational? = nil) {
        self.style = style
        self.value = value
        self.upper = style == .range ? upper : nil
    }
}

/// A target that starts on a date. A newer revision takes over from its own start date, so past days
/// keep the target they had. `target == nil` means the goal ends there.
public struct GoalRevision: DiaryRecord, Hashable {
    public static let kind = RecordKind.goal

    public enum Provenance: String, Sendable, Hashable, Codable { case user, onboardingPreset, imported }

    public var id: UUID
    public var metric: GoalMetric
    public var period: ReportPeriod
    public var target: GoalTarget?
    /// For week and month goals this is the first day of the first period it applies to.
    public var effectiveFrom: LocalDate
    public var createdAt: Date
    public var provenance: Provenance

    public init(
        id: UUID = UUID(), metric: GoalMetric, period: ReportPeriod, target: GoalTarget?, effectiveFrom: LocalDate,
        createdAt: Date, provenance: Provenance = .user
    ) {
        self.id = id
        self.metric = metric
        self.period = period
        self.target = target
        self.effectiveFrom = effectiveFrom
        self.createdAt = createdAt
        self.provenance = provenance
    }

    public var index: RecordIndex { RecordIndex(day: effectiveFrom, status: metric.description) }

    /// First day on which it applies. For a week that is the first day weeks begin on now.
    public func start(in calendar: ReportingCalendar) -> LocalDate { calendar.range(period, setFor: effectiveFrom).start }

    /// Takes back a change that has not started yet. Versions it replaced start on the same day, so they go with it,
    /// or one of them would apply instead. `nil` when nothing is left to take back.
    public func cancellation(from reader: RecordReading, calendar: ReportingCalendar) throws -> DiaryTransaction? {
        let versions = try reader.fetch(GoalRevision.self, .all).filter {
            $0.value.metric == metric && $0.value.period == period && $0.value.start(in: calendar) == start(in: calendar)
        }
        guard !versions.isEmpty else { return nil }
        var transaction = DiaryTransaction(action: .removeGoal)
        for version in versions { try transaction.delete(version) }
        return transaction
    }
}

/// One-off target for a single day, week or month. It never changes any other period.
public struct GoalOverride: DiaryRecord, Hashable {
    public static let kind = RecordKind.goalOverride

    public var id: UUID
    public var metric: GoalMetric
    public var period: ReportPeriod
    /// First day of the period it applies to.
    public var start: LocalDate
    public var target: GoalTarget
    public var note: String?

    public init(metric: GoalMetric, period: ReportPeriod, start: LocalDate, target: GoalTarget, note: String? = nil) {
        id = Self.id(metric: metric, period: period, start: start)
        self.metric = metric
        self.period = period
        self.start = start
        self.target = target
        self.note = note
    }

    public static func id(metric: GoalMetric, period: ReportPeriod, start: LocalDate) -> UUID {
        StableID.make("goal-override", metric.description, period.rawValue, start.iso)
    }

    public var index: RecordIndex { RecordIndex(day: start, status: metric.description) }
}

/// Target for a whole period, with the parts kept visible so differences can be shown openly.
public struct PeriodTarget: Sendable, Hashable {
    /// Sum of daily targets. `nil` for non-additive metrics or when no day has a target.
    public let rolled: GoalTarget?
    /// Days in the period that had a daily target.
    public let rolledDays: Int
    public let totalDays: Int
    /// Independent target for the period, if one was set.
    public let explicit: GoalTarget?

    /// An explicit period target replaces the rolled one. The two are never added.
    public var effective: GoalTarget? { explicit ?? rolled }
}

extension ReportingCalendar {
    /// Most of a week lies within this many days of its first one.
    fileprivate static let halfWeek = 3

    /// The day, week or month that a target applies to, given the first day of the one it was set for. When weeks have
    /// begun on another day since then, it is the week with most of the same days, so no past week changes its target.
    public func range(_ period: ReportPeriod, setFor start: LocalDate) -> DayRange {
        range(period, containing: period == .week ? start.adding(days: Self.halfWeek) : start)
    }
}

/// Resolves which target applies when.
///
/// Weeks are looked up by their first day. A target set while weeks began on another day is found from the week that
/// has most of its days, see `ReportingCalendar.range(_:setFor:)`.
public struct GoalBook: Sendable, Equatable {
    private let revisions: [GoalRevision]
    private let overrides: [UUID: GoalOverride]

    public init(revisions: [GoalRevision], overrides: [GoalOverride]) {
        // Latest start date wins. For the same date, the most recently created one wins.
        self.revisions = revisions.sorted {
            ($0.effectiveFrom, $0.createdAt, $0.id.uuidString) < ($1.effectiveFrom, $1.createdAt, $1.id.uuidString)
        }
        self.overrides = Dictionary(overrides.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
    }

    /// The version that applies to the day, week or month beginning on `day`.
    public func revision(for metric: GoalMetric, period: ReportPeriod, on day: LocalDate) -> GoalRevision? {
        guard period == .week else {
            return revisions.last { $0.metric == metric && $0.period == period && $0.effectiveFrom <= day }
        }
        // Counted in weeks from `day`, because of two versions for one week the newer applies, even if the older one was
        // set while weeks began on a later day.
        func weeks(_ version: GoalRevision) -> Int {
            (day.days(until: version.effectiveFrom) + ReportingCalendar.halfWeek).flooringDivision(by: 7)
        }
        return revisions.filter { $0.metric == metric && $0.period == period && weeks($0) <= 0 }.max {
            (weeks($0), $0.createdAt, $0.id.uuidString) < (weeks($1), $1.createdAt, $1.id.uuidString)
        }
    }

    /// Versions of one goal, newest first. Of several that start with the same day, week or month only the last one ever
    /// applied.
    public func history(of metric: GoalMetric, period: ReportPeriod, in calendar: ReportingCalendar) -> [GoalRevision] {
        let versions = revisions.filter { $0.metric == metric && $0.period == period }
        return Dictionary(grouping: versions) { $0.start(in: calendar) }.sorted { $0.key > $1.key }.compactMap { _, versions in
            versions.max { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
        }
    }

    /// The one-off for the day, week or month beginning on `start`. Its own `start` can differ after the week start moved.
    public func override(for metric: GoalMetric, period: ReportPeriod, start: LocalDate) -> GoalOverride? {
        // The nearest first, which is the very same week unless the week start moved.
        let shifts = period == .week ? [0, -1, 1, -2, 2, -3, 3] : [0]
        return shifts.lazy.compactMap {
            overrides[GoalOverride.id(metric: metric, period: period, start: start.adding(days: $0))]
        }.first
    }

    public func dailyTarget(_ metric: GoalMetric, on day: LocalDate) -> GoalTarget? {
        override(for: metric, period: .day, start: day)?.target
            ?? revision(for: metric, period: .day, on: day)?.target
    }

    /// Sum of daily targets over any run of days, for example the elapsed part of a month.
    public func rolledTarget(_ metric: GoalMetric, over range: DayRange) -> (target: GoalTarget, days: Int)? {
        guard metric.isAdditive else { return nil }
        let targets = range.days.compactMap { dailyTarget(metric, on: $0) }
        return GoalTarget.total(of: targets).map { ($0, targets.count) }
    }

    public func periodTarget(_ metric: GoalMetric, period: ReportPeriod, range: DayRange) -> PeriodTarget {
        if period == .day {
            let target = dailyTarget(metric, on: range.start)
            return PeriodTarget(rolled: target, rolledDays: target == nil ? 0 : 1, totalDays: 1, explicit: nil)
        }
        let rolled = rolledTarget(metric, over: range)
        return PeriodTarget(
            rolled: rolled?.target, rolledDays: rolled?.days ?? 0, totalDays: range.count,
            explicit: override(for: metric, period: period, start: range.start)?.target
                ?? revision(for: metric, period: period, on: range.start)?.target
        )
    }

    /// Everything that has or had a target, also when it was only ever set for one day, week or month.
    public var metrics: [GoalMetric] {
        var seen: Set<GoalMetric> = []
        let once = overrides.values.sorted { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }
        return (revisions.map(\.metric) + once.map(\.metric)).filter { seen.insert($0).inserted }
    }
}
