import Foundation

/// What dishes are compared on.
public enum OrderDimension: String, Sendable, Hashable, Codable, CaseIterable {
    /// Suits what the person avoids: clearly, or not certain.
    case suitability
    /// Distance from the wanted energy.
    case energy
    /// Missing protein.
    case protein
    /// Fat or carbohydrate beyond what suits the meal.
    case fat, carbohydrate
    case price
    /// How well the portion is known.
    case certainty
}

/// The day as it would look after this dish. Real intake stays as it is until the person confirms a meal.
public struct DayProjection: Sendable, Hashable {
    /// Confirmed so far, the same numbers the diary shows.
    public let eaten: NutrientTotals
    /// Confirmed so far plus the usual plate.
    public let withDish: NutrientTotals

    init(eaten: NutrientTotals, dish: NutrientTotals) {
        self.eaten = eaten
        var total = eaten
        total.merge(dish)
        withDish = total
    }
}

/// A dish that can be ordered, with everything behind its place in the list.
public struct RankedDish: Sendable, Hashable, Identifiable {
    public let dish: MenuDish
    public let estimate: DishEstimate
    /// `false` when something the person avoids cannot be ruled out. Clearly suitable dishes come first.
    public let isClearlySuitable: Bool
    public let notices: [OrderNotice]
    /// Kilocalories above (or below, negative) the wanted interval. Zero inside it, `nil` without one.
    public let energyGap: Rational?
    /// Grams missing to the protein goal of this meal. Zero when it is met, `nil` without a goal.
    public let proteinShortfall: Rational?
    /// Usual energy as a part of the daily target.
    public let shareOfDay: Rational?
    /// Usual energy as a part of what is left today. `nil` when nothing is left.
    public let shareOfRemaining: Rational?
    public let projection: DayProjection

    public var id: UUID { dish.id }
}

/// One difference between two dishes, with the numbers behind it.
public struct OrderTradeOff: Sendable, Hashable {
    public let dimension: OrderDimension
    /// Value of this dish and of the other one: kcal, grams, price, or the width of the energy range as a part
    /// of the usual value. For `.suitability` 1 means clearly suitable and 0 means not certain.
    public let value: Rational
    public let other: Rational
    public let isAdvantage: Bool
    /// Component that brings most of this nutrient, for example 228 g of chicken.
    public let source: MealComponent?
}

public struct OrderAdvice: Sendable, Hashable {
    /// Another dish is at least as good on everything compared and better on one thing.
    public struct Outranked: Sendable, Hashable {
        public let dish: RankedDish
        public let by: UUID
    }

    public struct Unscored: Sendable, Hashable {
        public let dish: MenuDish
        public let reason: DishUnscored
    }

    public struct SetAside: Sendable, Hashable {
        public let dish: MenuDish
        public let reason: SetAsideReason
    }

    public struct SizeOption: Sendable, Hashable {
        public let size: OrderSize
        public let dish: RankedDish
    }

    /// `nil` when no dish on the menu both suits the person and can be estimated.
    public let recommendation: RankedDish?
    public let fallback: RankedDish?
    /// What speaks for and against the recommendation compared with the fallback, deciding difference first.
    public let why: [OrderTradeOff]
    /// The rest of the shortlist, best first.
    public let alternatives: [RankedDish]
    public let outranked: [Outranked]
    public let unscored: [Unscored]
    public let setAside: [SetAside]
    /// One dish per size, when neither a size nor an interval was asked for.
    public let sizeOptions: [SizeOption]
    /// Interval and protein goal the ranking used. `nil` without a target.
    public let energyInterval: ClosedRange<Rational>?
    public let proteinGoal: Rational?
}
