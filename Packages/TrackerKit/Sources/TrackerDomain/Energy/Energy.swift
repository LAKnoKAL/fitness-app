import Foundation

/// How far a health metric can be trusted for one day.
public enum MetricCoverage: String, Sendable, Hashable, Codable {
    /// Nothing readable. Not the same as zero, and not the same as "access denied".
    case unavailable
    /// Some data, but the day is still running or has gaps.
    case partial
    case usable
}

public struct MetricReading: Sendable, Hashable, Codable {
    public var value: Rational?
    public var coverage: MetricCoverage
    public var firstSample: Date?
    public var lastSample: Date?

    public init(
        value: Rational?, coverage: MetricCoverage, firstSample: Date? = nil, lastSample: Date? = nil
    ) {
        self.value = value
        self.coverage = value == nil ? .unavailable : coverage
        self.firstSample = firstSample
        self.lastSample = lastSample
    }

    public static let unavailable = MetricReading(value: nil, coverage: .unavailable)
}

/// Total burn from Health: resting plus active over the same day, once.
/// Workouts, steps and exercise minutes are already inside active energy and are never added.
public enum EnergyMath {
    public static func burn(resting: MetricReading, active: MetricReading) -> Rational? {
        guard resting.coverage == .usable, active.coverage == .usable,
              let resting = resting.value, let active = active.value else { return nil }
        return resting + active
    }

    /// Intake minus burn. Negative means an estimated deficit. Needs both sides for the same period.
    public static func balance(intake: Rational?, burn: Rational?) -> Rational? {
        guard let intake, let burn else { return nil }
        return intake - burn
    }

    /// Food budget. Exercise never changes it.
    public static func remaining(target: Rational, intake: Rational) -> Rational { target - intake }
}

/// Mifflin-St Jeor resting estimate. Kept apart from Health totals and never combined with them.
public struct RestingEstimate: Sendable, Hashable {
    public enum Coefficient: Int, Sendable, Hashable, Codable, CaseIterable {
        case male = 5
        case female = -161
    }

    public static func kilocaloriesPerDay(
        kilograms: Rational, centimeters: Rational, years: Int, coefficient: Coefficient
    ) -> Rational {
        kilograms * 10 + centimeters * "6.25" - Rational(years) * 5 + Rational(coefficient.rawValue)
    }
}

/// Optional whole-day estimate for someone without usable Health totals.
public enum ExpenditureModel: Sendable, Hashable, Codable {
    case none
    /// Resting estimate times an activity factor the person picked.
    case formula(activityFactor: Rational)
    /// The person's own maintenance number, unverified.
    case manual(kilocalories: Rational)
}
