import Foundation

extension DishEstimator {
    /// "Борщ 300 г", typed or seen on a plate: one food for the whole dish, estimated from its usual ingredients.
    ///
    /// Its source is `.estimate`, and `energyRange` says how far off it may be. `nil` for a drink, for a dish the lexicon cannot take
    /// apart, and for a single product: there the question is which product it was.
    ///
    /// - Parameters:
    ///   - amount: Weight or volume of the whole dish. Without one the values are for an ordinary portion, which becomes the serving
    ///     size. How much was eaten stays a question.
    ///   - id: Of the component the food is for. The food gets an identifier of its own from it.
    /// - Returns: The food and what was taken for granted, for `MealComponent.assumptions`.
    func food(named name: String, amount: Measure?, id: UUID) -> (food: FoodSnapshot, assumptions: [String])? {
        let words = TextNormalizer.words(name), terms = DishLexicon.terms.matches(in: words).map(\.value)
        // The usual amounts are those of a plate. Milk and sugar would take the place of the tea.
        guard !terms.contains(where: Self.isDrink), !Self.leavesOutUnlisted(terms) else { return nil }
        // "Філе" stands for what was eaten: only the weight on a menu includes the head and the bones of a fish.
        let dish = MenuDish(id: id, name: name, details: "філе", portion: amount.map { MenuPortion([$0.amount], $0.unit) })
        let addedOil = StableID.make("menu-component", id.uuidString, DishFoods.hiddenOil.key)
        guard let estimate = try? estimate(dish).get(), estimate.basis == .ingredients,
              Self.isComplete(estimate, count: estimate.components.filter { $0.id != addedOil }.count, words, terms),
              amount?.unit != .milliliter || estimate.assumptions.contains(.brothWithoutNutrients),
              let energy = estimate.range(of: .energy) else { return nil }

        let plate = estimate.usual, total = Measure(plate.amounts.sum() + plate.withoutNutrients, amount?.unit ?? .gram)
        let nutrients = NutrientVector(plate.totals.vector.amounts.mapValues { value in
            NutrientAmount(value.value, qualifier: value.qualifier == .equals ? .approximate : value.qualifier, isPartial: value.isPartial)
        })
        let conventions = Set(estimate.components.map(\.food.carbohydrateConvention))
        let holdsDairy = estimate.components.contains { $0.food.dairy == .explicit }
        let food = FoodSnapshot(
            id: StableID.make("dish-food", id.uuidString), name: name, basis: total, nutrients: nutrients,
            packaging: Packaging(servingSize: amount == nil ? total : nil), state: .asPrepared,
            carbohydrateConvention: conventions.first.flatMap { conventions.count == 1 ? $0 : nil } ?? .unknown,
            dairy: dish.dairy.status == .unknown && holdsDairy ? .possible : dish.dairy.status,
            source: FoodSource(kind: .estimate, version: ReferenceFoods.version, attribution: ReferenceFoods.attribution),
            energyRange: min(energy.low, energy.usual * (1 - Self.tolerance))...max(energy.high, energy.usual * (1 + Self.tolerance))
        )
        let codes = DishAssumption.allCases.filter { code in
            // Butter somebody named is no hidden oil.
            estimate.assumptions.contains(code) && (code != .hiddenOil || estimate.components.contains { $0.id == addedOil })
        }
        return (food, [estimate.components.map(\.food.name).joined(separator: " + ")] + codes.map(\.rawValue))
    }

    /// An estimate is never closer than a printed value may be. For most nutrients that is a fifth (EU guidance on tolerances for
    /// labels, December 2012).
    private static let tolerance: Rational = "0.2"

    /// Whether the parts make the dish. A sandwich or a roll is what it is filled with, and nobody said that. "Смажена картопля" is one
    /// product and the fat it was fried in.
    private static func isComplete(_ estimate: DishEstimate, count: Int, _ words: [String], _ terms: [DishTerm]) -> Bool {
        let hasProtein = estimate.parts.contains(.protein)
        // The lexicon passes over a cutlet, because a menu names its meat. "Котлети з рисом" is not the rice alone.
        guard hasProtein || !words.contains(where: { word in shapesOfMeat.contains(where: word.hasPrefix) }) else { return false }
        return count > 1 || terms.contains(where: isCooked) || (estimate.assumptions.contains(.typicalRecipe) && hasProtein)
    }

    private static let shapesOfMeat = ["котлет", "тефтел", "фрикадел", "рулет", "cutlet", "meatball", "kotlet", "klopsik"]

    /// "Борщ без м'яса": meat is no ingredient of its own, so the usual recipe would still count its beef.
    private static func leavesOutUnlisted(_ terms: [DishTerm]) -> Bool {
        zip(terms, terms.dropFirst()).contains { if case (.without, .unlisted) = $0 { true } else { false } }
    }

    private static func isDrink(_ term: DishTerm) -> Bool {
        switch term {
        case .drink: true
        case .food(let ingredient): ingredient.role == .drink
        default: false
        }
    }

    private static func isCooked(_ term: DishTerm) -> Bool {
        if case .method(let method) = term { method != .raw } else { false }
    }
}
