import Foundation

/// Lowest, usual and highest plausible value for one dish. An illustration of what is unknown, not a
/// statistical statement: it says nothing about how likely each end is.
public struct DishRange: Sendable, Hashable {
    public let low: Rational
    public let usual: Rational
    public let high: Rational

    public init(low: Rational, usual: Rational, high: Rational) {
        self.low = low
        self.usual = usual
        self.high = high
    }

    /// Width compared with the usual value. Zero when the menu prints the number.
    public var spread: Rational { (high - low).divided(by: usual) ?? 0 }
}

/// The whole dish served one particular way.
public struct DishPlate: Sendable, Hashable {
    /// Amount of each component, in the order of `DishEstimate.components` and in the unit it was entered in.
    public let amounts: [Rational]
    /// Grams of broth, or of head and bones. Part of the printed weight, never of the nutrition.
    public let withoutNutrients: Rational
    public let totals: NutrientTotals
}

/// What a dish holds, and how that is known.
public struct DishEstimate: Sendable, Hashable {
    public enum Basis: String, Sendable, Hashable, Codable, CaseIterable {
        /// Nutrition printed on the menu.
        case printed
        /// A complete record of this dish.
        case record
        /// Put together from ingredients.
        case ingredients
    }

    public let basis: Basis
    /// Usual amounts with their limits, ready for a `MealEntry`.
    public let components: [MealComponent]
    /// What each component is on the plate, in the same order.
    public let parts: [DishPart]
    /// What each component stands for, in the same order. Empty when the dish is known only as a whole.
    let ingredients: [DishIngredient]
    /// The same dish at its lightest, as usual and at its richest. With a printed weight all three weigh the same.
    public let lightest: DishPlate
    public let usual: DishPlate
    public let richest: DishPlate
    /// Things on the menu's list without a reference food. A printed weight is shared out between the others.
    /// Herbs, spices and lemon are left out without a mention.
    public let notCounted: [String]
    /// `nil` when the whole dish is known.
    let split: PlateSplit?

    /// Limits over all plates this could be. `nil` when the nutrient is not known for every component.
    ///
    /// The plate with the least protein is not the one with the least energy, so each nutrient has its own ends.
    public func range(of nutrient: NutrientID) -> DishRange? {
        guard let usual = usual.totals[nutrient].completeValue else { return nil }
        guard let split else { return DishRange(low: usual, usual: usual, high: usual) }
        let density = components.map { component in
            (component.food.nutrients[nutrient]?.value ?? 0).divided(by: component.food.basis.amount) ?? 0
        } + [0]
        let ends = [false, true].map { most in
            zip(split.extreme(density, most: most), density).map { $0 * $1 }.sum()
        }
        return DishRange(low: min(ends[0], usual), usual: usual, high: max(ends[1], usual))
    }

    /// The component that brings most of a nutrient.
    public func mainSource(of nutrient: NutrientID) -> MealComponent? {
        components.max { a, b in
            (a.contribution?[nutrient]?.value ?? 0) < (b.contribution?[nutrient]?.value ?? 0)
        }
    }

    public var isDrink: Bool { parts.allSatisfy { $0 == .drink } }

    public var assumptions: Set<DishAssumption> {
        Set(components.flatMap(\.assumptions).compactMap(DishAssumption.init))
    }
}

/// Why a dish has no estimate. An honest gap is more useful than an invented number.
public enum DishUnscored: Error, Sendable, Hashable {
    /// The text names no food that has a reference entry.
    case noKnownIngredients
    /// Too much of it is unknown. Carries the words as printed, lowercased.
    case unknownIngredients([String])
    /// A set, a business lunch or a dish for two.
    case severalDishes
    /// A drink whose composition is not in the table.
    case drink
    /// Nutrition is known per 100 g or ml, and the menu prints no matching weight.
    case weightNotStated
    /// The food table the estimator was given has no entry with these slugs.
    case missingFoods([String])
}
