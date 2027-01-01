/// How a value stands against its target. Neutral on purpose: the app picks the words, and none of them is a
/// verdict on the person.
public enum GoalStatus: String, Sendable, Hashable, Codable, CaseIterable {
    /// Not enough data to tell. Never presented as met.
    case unknown
    /// The period is still running and can go either way.
    case undecided
    case met
    case below
    case above
}

/// A target for a set of days next to what is known about those same days.
public struct TargetComparison: Sendable, Hashable {
    public let target: GoalTarget
    /// Days the target covers.
    public let days: Int
    /// `nil` when nothing is known about them.
    public let actual: Rational?

    /// Actual minus target. For a range this is the distance to its nearer end, and zero inside it.
    public var difference: Rational? {
        guard let actual else { return nil }
        guard target.style == .range, let upper = target.upper else { return actual - target.value }
        let ends = [target.value, upper].sorted()
        return actual < ends[0] ? actual - ends[0] : actual > ends[1] ? actual - ends[1] : 0
    }

    /// The target as it falls on one of its days, to stand next to a daily mean.
    public var perDay: GoalTarget {
        GoalTarget(target.style, target.value / Rational(days), upper: target.upper.map { $0 / Rational(days) })
    }
}

/// One metric against its goal. Every way of counting stays separate, so differences are visible.
public struct TargetReport: Sendable, Hashable {
    /// Daily targets added up over the whole period. `nil` for weight and adherence, which do not add up.
    public let rolled: GoalTarget?
    /// Days of the period that had a daily target.
    public let rolledDays: Int
    /// How the days that have started stand against their own daily targets. Empty without daily targets, for a planning
    /// reference, and for weight and adherence.
    public let dayStatuses: [GoalStatus: Int]
    /// Independent target for the whole period. When set it replaces the rolled one. They are never added.
    public let explicit: GoalTarget?
    /// The target for the whole period: the explicit one, otherwise the rolled one. While the period runs,
    /// the actual side is what is known so far. A goal that started mid-period covers only its own days.
    public let full: TargetComparison
    /// Days that have started, against their daily targets. `nil` while the period runs on an independent
    /// target only, because that one is never split into equal days.
    public let elapsed: TargetComparison?
    /// Complete days against the daily targets of those same days.
    public let completeDays: TargetComparison?
    /// Room left up to the target, negative once it is passed. Exercise never changes it.
    /// With nothing confirmed yet in a running period, all of it is left.
    public let remaining: Rational?
    /// `nil` when the target is only a planning reference.
    public let status: GoalStatus?

    /// Explicit minus rolled, when both exist. Of a range the upper end counts, as it does for what is left.
    public var explicitDifference: Rational? {
        guard let explicit, let rolled else { return nil }
        return explicit.ceiling - rolled.ceiling
    }
}

extension GoalTarget {
    /// Distance from an "about" target that still counts as on target. Display rules, not nutrition advice.
    /// Body weight needs a much tighter one: ten percent of it would be a very different person.
    private static let aboutShare: Rational = "0.1"
    private static let aboutShareOfWeight: Rational = "0.01"

    /// Adds daily targets up. One kind keeps its meaning. Of different kinds the lower and the upper ends are added
    /// apart, so that days which all meet their own target also meet the sum.
    static func total(of targets: [GoalTarget]) -> GoalTarget? {
        guard let first = targets.first else { return nil }
        if first.style != .range, targets.allSatisfy({ $0.style == first.style }) {
            return GoalTarget(first.style, targets.map(\.value).sum())
        }
        let ends = targets.map { $0.bounds(about: aboutShare) }
        let lower = ends.map { $0.lower ?? 0 }.sum(), upper = ends.compactMap(\.upper)
        // "At most" begins at zero, and one day without an upper end leaves the sum without one.
        return upper.count == targets.count ? GoalTarget(.range, lower, upper: upper.sum()) : GoalTarget(.atLeast, lower)
    }

    /// Upper end of what the target allows, used for the remaining budget.
    public var ceiling: Rational { max(value, upper ?? value) }

    private func bounds(about share: Rational) -> (lower: Rational?, upper: Rational?) {
        switch style {
        case .atMost: return (nil, value)
        case .atLeast: return (value, nil)
        case .range: return (min(value, upper ?? value), upper.map { max(value, $0) })
        case .about:
            let slack = value.magnitude * share
            return (value - slack, value + slack)
        }
    }

    /// Judges a value that lies somewhere between `low` and `high`. `high == nil` means more may still be
    /// recorded. Only an answer that holds for the whole span is given, so unknown never turns into met.
    func status(low: Rational, high: Rational?, for metric: ReportMetric, isOver: Bool) -> GoalStatus {
        let bounds = bounds(about: metric == .weight ? Self.aboutShareOfWeight : Self.aboutShare)
        if let upper = bounds.upper, low > upper { return .above }
        if let lower = bounds.lower, let high, high < lower { return .below }
        let reachesLower = bounds.lower.map { low >= $0 } ?? true
        let staysUnderUpper = bounds.upper.map { upper in high.map { $0 <= upper } ?? false } ?? true
        if reachesLower && staysUnderUpper { return .met }
        return isOver ? .unknown : .undecided
    }
}
