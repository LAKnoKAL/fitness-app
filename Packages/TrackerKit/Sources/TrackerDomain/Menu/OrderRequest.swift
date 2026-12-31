import Foundation

/// How much someone wants to eat now.
public enum OrderSize: String, Sendable, Hashable, Codable, CaseIterable {
    case light, regular, filling

    /// Part of a day's target. A transparent product choice without clinical meaning.
    ///
    /// The shares refer to the whole target and never to what is left of it, so a skipped breakfast does not
    /// turn lunch into a double portion.
    var shareOfDay: ClosedRange<Rational> {
        switch self {
        case .light: Rational("0.15")...Rational("0.25")
        case .regular: Rational("0.25")...Rational("0.4")
        case .filling: Rational("0.35")...Rational("0.5")
        }
    }
}

/// Everything the ranking looks at. It stays on the phone.
public struct OrderRequest: Sendable, Hashable {
    /// Daily targets. A nutrient without one is not judged.
    public var targets: [NutrientID: GoalTarget]
    /// Confirmed intake of the day so far.
    public var eaten: NutrientTotals
    public var size: OrderSize?
    /// Long gaps favour the upper half of the chosen size, short ones the lower half.
    public var hoursToNextMeal: Rational?
    /// Replaces the interval derived from the target and the size.
    public var energyInterval: ClosedRange<Rational>?
    /// Grams of protein wanted in this meal. Replaces the share of the daily target.
    public var proteinGoal: Rational?
    public var preferences: DietPreferences

    public init(
        targets: [NutrientID: GoalTarget] = [:], eaten: NutrientTotals = NutrientTotals(), size: OrderSize? = nil,
        hoursToNextMeal: Rational? = nil, energyInterval: ClosedRange<Rational>? = nil, proteinGoal: Rational? = nil,
        preferences: DietPreferences = DietPreferences()
    ) {
        self.targets = targets
        self.eaten = eaten
        self.size = size
        self.hoursToNextMeal = hoursToNextMeal
        self.energyInterval = energyInterval
        self.proteinGoal = proteinGoal
        self.preferences = preferences
    }

    /// Takes the targets of one day and what was confirmed on it. Planned food is not eaten and not counted.
    public init(day: LocalDate, goals: GoalBook, intake: DayIntake?, preferences: DietPreferences = DietPreferences()) {
        var targets: [NutrientID: GoalTarget] = [:]
        for nutrient in [NutrientID.energy, .protein, .fat, .carbohydrate] {
            targets[nutrient] = goals.dailyTarget(.nutrient(nutrient), on: day)
        }
        self.init(targets: targets, eaten: intake?.eaten ?? NutrientTotals(), preferences: preferences)
    }
}

/// What one meal should bring, derived from the day.
struct MealGoals: Sendable {
    let energy: ClosedRange<Rational>?
    /// Grams of protein that count as enough.
    let protein: Rational?
    /// Most of a nutrient that still suits this meal, for targets that set an upper end.
    let limits: [NutrientID: Rational]
    /// Ordinary interval of every size, for the options shown when nobody chose one.
    let sizes: [OrderSize: ClosedRange<Rational>]

    init(_ request: OrderRequest) {
        func ordinary(_ nutrient: NutrientID, _ size: OrderSize) -> ClosedRange<Rational>? {
            guard let target = request.targets[nutrient], target.value.isPositive else { return nil }
            return size.shareOfDay.lowerBound * target.value...size.shareOfDay.upperBound * target.ceiling
        }
        func wanted(_ nutrient: NutrientID) -> ClosedRange<Rational>? {
            guard let target = request.targets[nutrient],
                  let interval = ordinary(nutrient, request.size ?? .regular) else { return nil }
            // A chosen size is taken at its word. Otherwise what is left of the day guides the meal, as long as at
            // least a light one fits into it. After that it changes nothing: a day over target is no reason to eat
            // less now.
            let left = target.ceiling - request.eaten[nutrient].known
            let light = OrderSize.light.shareOfDay.lowerBound * target.value
            guard request.size == nil, left >= light, left < interval.upperBound else { return interval }
            return (left < interval.lowerBound ? light : interval.lowerBound)...left
        }

        sizes = Dictionary(uniqueKeysWithValues: OrderSize.allCases.compactMap { size in
            ordinary(.energy, size).map { (size, $0) }
        })
        energy = request.energyInterval ?? wanted(.energy).map { interval in
            let middle = (interval.lowerBound + interval.upperBound) / 2
            guard let hours = request.hoursToNextMeal else { return interval }
            if hours >= 6 { return middle...interval.upperBound }
            return hours <= 2 ? interval.lowerBound...middle : interval
        }

        var limits: [NutrientID: Rational] = [:]
        for nutrient in [NutrientID.fat, .carbohydrate] where request.targets[nutrient]?.style != .atLeast {
            limits[nutrient] = wanted(nutrient)?.upperBound
        }
        let proteinTarget = request.targets[.protein]
        if proteinTarget?.style == .atMost { limits[.protein] = wanted(.protein)?.upperBound }
        self.limits = limits

        if let goal = request.proteinGoal {
            protein = goal
        } else if let proteinTarget, proteinTarget.style != .atMost, proteinTarget.value.isPositive {
            let share = (request.size ?? .regular).shareOfDay
            let left = max(0, proteinTarget.value - request.eaten[.protein].known)
            protein = min((share.lowerBound + share.upperBound) / 2 * proteinTarget.value, left)
        } else {
            protein = nil
        }
    }
}
