/// Whole-day expenditure from a formula or from the person's own number, for someone without usable Health totals.
///
/// A series of its own: it is never added to Health values, never fills their gaps and never moves the food budget.
public enum ModeledExpenditure: Sendable, Hashable {
    case estimate(kilocaloriesPerDay: Rational)
    case unavailable(Set<Reason>)

    public enum Reason: String, Sendable, Hashable, CaseIterable {
        /// No estimate was asked for.
        case notChosen
        /// The formula describes adults. A stated birth year has to prove the person is at least 18.
        case notAnAdult
        case birthYearMissing, heightMissing, weightMissing, coefficientMissing
        /// An input that can only be a typing mistake.
        case implausibleInput
    }

    /// Typing-mistake guards, not medical limits.
    private static let plausibleCentimeters: ClosedRange<Rational> = 100...250
    private static let plausibleKilograms: ClosedRange<Rational> = 30...400
    private static let plausibleActivityFactor: ClosedRange<Rational> = 1...3
    private static let plausibleKilocalories: ClosedRange<Rational> = 500...10_000
    private static let oldestAge = 120

    public var kilocaloriesPerDay: Rational? {
        if case .estimate(let value) = self { return value }
        return nil
    }

    /// `day` decides the age, so an estimate for last year does not change on a birthday.
    public init(_ model: ExpenditureModel, profile: BodyProfile, on day: LocalDate) {
        // Only the birth year is stored, so this is the age reached during that year.
        let age = profile.birthYear.map { day.year - $0 }
        var reasons: Set<Reason> = []
        // In the year someone turns 18 the birthday may still be ahead.
        if let age, age <= 18 { reasons.insert(.notAnAdult) }
        if let age, age > Self.oldestAge { reasons.insert(.implausibleInput) }

        switch model {
        case .none:
            self = .unavailable([.notChosen])
        case .manual(let kilocalories):
            if !Self.plausibleKilocalories.contains(kilocalories) { reasons.insert(.implausibleInput) }
            self = reasons.isEmpty ? .estimate(kilocaloriesPerDay: kilocalories) : .unavailable(reasons)
        case .formula(let activityFactor):
            if age == nil { reasons.insert(.birthYearMissing) }
            if profile.heightCentimeters == nil { reasons.insert(.heightMissing) }
            if profile.weightKilograms == nil { reasons.insert(.weightMissing) }
            if profile.coefficient == nil { reasons.insert(.coefficientMissing) }
            if !Self.plausibleActivityFactor.contains(activityFactor)
                || profile.heightCentimeters.map(Self.plausibleCentimeters.contains) == false
                || profile.weightKilograms.map(Self.plausibleKilograms.contains) == false {
                reasons.insert(.implausibleInput)
            }
            guard reasons.isEmpty, let age, let height = profile.heightCentimeters,
                  let weight = profile.weightKilograms, let coefficient = profile.coefficient else {
                self = .unavailable(reasons)
                return
            }
            let resting = RestingEstimate.kilocaloriesPerDay(
                kilograms: weight, centimeters: height, years: age, coefficient: coefficient
            )
            self = .estimate(kilocaloriesPerDay: resting * activityFactor)
        }
    }
}

/// Rough net energy of a workout entered by hand, from a Compendium MET value.
/// Description only: it belongs to no total, neither burn from Health nor the activity-factor estimate.
public struct WorkoutEstimate: Sendable, Hashable {
    public let met: Rational
    public let kilograms: Rational
    public let minutes: Rational
    /// Where the MET value comes from, with its version, for example "2024 Adult Compendium, 02054".
    public let source: String

    /// `nil` unless every number is positive.
    public init?(met: Rational, kilograms: Rational, minutes: Rational, source: String) {
        guard met.isPositive, kilograms.isPositive, minutes.isPositive else { return nil }
        self.met = met
        self.kilograms = kilograms
        self.minutes = minutes
        self.source = source
    }

    /// One MET is rest, which happens with or without the workout.
    public var netKilocalories: Rational { max(met - 1, 0) * kilograms * minutes / 60 }
}
